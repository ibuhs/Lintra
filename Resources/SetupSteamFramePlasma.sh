#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu

if [ "$(id -u)" -ne 0 ]; then
    echo "Run the setup with sudo." >&2
    exit 1
fi
if ! grep -Eq '^VARIANT_ID=("vr"|vr)$' /usr/lib/os-release ||
    [ ! -x /usr/bin/startplasma-x11 ] || ! id steamos >/dev/null 2>&1; then
    echo "This setup requires the Steam Frame OS guest with Plasma X11." >&2
    exit 1
fi

configure_discover() {
    command -v flatpak >/dev/null || return 0

    # Store apps under /home. The Steam Frame system Flatpak installation uses
    # /var and its Discover transactions can fail during revokefs cleanup.
    runuser -u steamos -- timeout 30 flatpak remote-add --user --if-not-exists \
        flathub https://dl.flathub.org/repo/flathub.flatpakrepo || return 1
    runuser -u steamos -- flatpak remote-modify --user --enable --enumerate flathub || return 1
    runuser -u steamos -- timeout 30 flatpak update --user --appstream --noninteractive flathub || return 1

    system_remotes=$(flatpak remotes --system --columns=name,url) || return 1
    if printf '%s\n' "$system_remotes" | awk '
        $1 == "flathub" && $2 ~ /^https:\/\/(dl\.)?flathub\.org\/repo\/?$/ {found = 1}
        END {exit !found}
    '; then
        # Hide the duplicate catalog while retaining the system remote.
        flatpak remote-modify --system --no-enumerate flathub || return 1
    fi
    echo "Discover is set up to install new Flathub apps for steamos. Reopen Discover if it is running."
}

if [ "${1:-}" = --configure-discover ]; then
    configure_discover
    exit $?
fi

config=/etc/lintra-steam-frame-plasma
install -d -m 0755 "$config/xsessions"

cat >"$config/sddm.conf" <<'CONF'
[General]
DisplayServer=x11

[Autologin]
User=steamos
Session=lintra-plasma-x11.desktop
Relogin=false
CONF

cat >"$config/xorg.conf" <<'CONF'
Section "Device"
    Identifier "Lintra VirtIO GPU"
    Driver "modesetting"
    Option "AccelMethod" "none"
    Option "SWcursor" "true"
EndSection
CONF

cat >"$config/xsessions/lintra-plasma-x11.desktop" <<'DESKTOP'
[Desktop Entry]
Name=Plasma (Lintra X11)
Type=Application
Exec=/bin/sh /etc/lintra-steam-frame-plasma/session.sh
TryExec=/usr/bin/startplasma-x11
DesktopNames=KDE
DESKTOP

cat >"$config/session.sh" <<'SESSION'
#!/bin/sh
export QT_QUICK_BACKEND=software QT_XCB_GL_INTEGRATION=none KWIN_COMPOSE=N
exec /usr/bin/startplasma-x11
SESSION

cat >"$config/desktop-mode.sh" <<'CHECK'
#!/bin/sh
# Lintra writes ASCII 1 in byte 0 of the desktop media for a Desktop boot.
for attempt in 1 2 3 4 5; do
    for controller in /sys/class/nvme/nvme*; do
        [ -r "$controller/serial" ] || continue
        read -r serial <"$controller/serial" || continue
        [ "$serial" = UBUNTUIOSGUI ] || continue
        volume=/dev/$(basename "$controller")n1
        [ -b "$volume" ] || continue
        [ "$(head -c 1 "$volume")" = 1 ]
        exit $?
    done
    sleep 1
done
exit 1
CHECK

cat >"$config/start.sh" <<'START'
#!/bin/sh
set -eu

config=/etc/lintra-steam-frame-plasma
runtime=/run/systemd/system/sddm.service.d
install -d -m 0755 "$runtime"
install -D -m 0644 "$config/xorg.conf" /etc/X11/xorg.conf.d/90-lintra-steam-frame-plasma.conf
cat >"$runtime/90-lintra-software.conf" <<'UNIT'
[Service]
Environment=QT_QUICK_BACKEND=software QT_XCB_GL_INTEGRATION=none
UNIT

# Keep the existing SteamOS configuration underneath these boot-local mounts.
if ! mountpoint -q /etc/sddm.conf; then
    test -e /etc/sddm.conf || touch /etc/sddm.conf
    mount --bind "$config/sddm.conf" /etc/sddm.conf
fi
if ! mountpoint -q /usr/share/xsessions; then
    mount --bind "$config/xsessions" /usr/share/xsessions
fi

systemctl daemon-reload
systemctl start --no-block sddm.service

for attempt in $(seq 1 75); do
    if pgrep -u steamos -x kwin_x11 >/dev/null &&
        pgrep -u steamos -x plasmashell >/dev/null; then
        for socket in /tmp/.X11-unix/X*; do
            [ -S "$socket" ] || continue
            if [ -c /dev/ttyAMA0 ]; then
                printf '\nLintra virtual display is active.\nLintra desktop is ready.\n' >/dev/ttyAMA0
            fi
            exit 0
        done
    fi
    sleep 1
done
if [ -c /dev/ttyAMA0 ]; then
    printf '\nPlasma startup timed out. Run journalctl -u lintra-steam-frame-plasma -u sddm -b.\n' >/dev/ttyAMA0
fi
exit 1
START

cat >/etc/systemd/system/lintra-steam-frame-plasma.service <<'UNIT'
[Unit]
Description=Start KDE Plasma when Lintra requests Steam Frame desktop mode
After=local-fs.target systemd-udev-trigger.service systemd-user-sessions.service

[Service]
Type=exec
StandardOutput=journal+console
StandardError=journal+console
ExecCondition=/bin/sh /etc/lintra-steam-frame-plasma/desktop-mode.sh
ExecStart=/bin/sh /etc/lintra-steam-frame-plasma/start.sh

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable --now lintra-steam-frame-plasma.service
echo "Plasma is set up. Choose Open Desktop if you started with Plasma, or shut down and start Plasma from the card."
if ! configure_discover; then
    echo "Flathub setup did not finish. Run this setup script with --configure-discover when SteamOS is online." >&2
fi
