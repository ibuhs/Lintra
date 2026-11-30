#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

[ "$(id -u)" -eq 0 ] || fail "Sign in with an account that can run sudo or doas."
[ "$(uname -m)" = aarch64 ] || [ "$(uname -m)" = arm64 ] ||
    fail "Desktop setup requires an ARM64 guest."
. /etc/os-release

case "${1:-}:$ID:${2:-}" in
    debian:debian:xfce|armbian:armbian:xfce|armbian:debian:xfce|armbian:ubuntu:xfce) ;;
    fedora:fedora:xfce|alpine:alpine:xfce|centos:centos:gnome) ;;
    arch:arch:xfce|arch:archarm:xfce|freebsd:freebsd:xfce|kali:kali:xfce) ;;
    *) fail "This desktop option does not match the installed operating system." ;;
esac

case "$1" in
    centos) service=gdm; display=wayland; name=GNOME ;;
    kali) service=lightdm; display=fbdev; name=Xfce ;;
    freebsd) service=lightdm; display=scfb; name=Xfce ;;
    *) service=lightdm; display=kms; name=Xfce ;;
esac

hosts_override=
recover_kali_network() {
    [ -z "$(ip -4 route show default)" ] || return 0
    for nic in /sys/class/net/*; do
        # Match Lintra's virtual adapter before applying its user-mode network addresses.
        [ "$(cat "$nic/address" 2>/dev/null)" = 02:57:49:4e:00:01 ] || continue
        dev=${nic##*/}
        printf '%s\n' "Bringing up Kali’s virtual network adapter."
        ip link set dev "$dev" up
        if [ -z "$(ip -4 address show dev "$dev" scope global)" ]; then
            ip -4 address replace 10.0.2.15/24 dev "$dev"
        fi
        if [ -z "$(ip -4 route show default)" ]; then
            ip -4 route add default via 10.0.2.2 dev "$dev" ||
                [ -n "$(ip -4 route show default)" ] ||
                fail "Kali could not connect to Lintra’s virtual network gateway."
        fi
        return 0
    done
    fail "Kali has no default IPv4 route and could not find Lintra’s virtual network adapter."
}

run_apt() {
    if [ -n "$hosts_override" ]; then
        # Only apt sees the host's DNS result. The guest keeps its own resolver configuration.
        unshare --mount --propagation private /bin/sh -c '
            mount --bind "$1" /etc/hosts || exit
            shift
            exec apt-get "$@"
        ' lintra-apt "$hosts_override" "$@"
    else
        apt-get "$@"
    fi
}

if [ "$ID" = freebsd ]; then
    xorg=/usr/local/etc/X11
    lightdm=/usr/local/etc/lightdm
else
    xorg=/etc/X11
    lightdm=/etc/lightdm
fi

install -d /usr/local/libexec
install -m 0755 "$(dirname "$0")/guest-desktop-media.sh" /usr/local/libexec/lintra-desktop-media

if [ "$display" = wayland ]; then
    install -d /etc/udev/rules.d /etc/environment.d
    cat > /etc/udev/rules.d/71-lintra-wayland.rules <<'RULE'
SUBSYSTEM=="drm", ENV{DEVTYPE}=="drm_minor", KERNELS=="simple-framebuffer.0", TAG+="mutter-device-ignore"
RULE
    cat > /etc/environment.d/90-lintra-graphics.conf <<'ENVIRONMENT'
MUTTER_DEBUG_DISABLE_HW_CURSORS=1
LIBGL_ALWAYS_SOFTWARE=1
ENVIRONMENT
else
    install -d "$xorg/xorg.conf.d" "$lightdm/lightdm.conf.d"
    if [ "$display" = scfb ]; then
        cat > "$xorg/xorg.conf.d/90-lintra-display.conf" <<'XORG'
Section "Device"
    Identifier "Lintra EFI framebuffer"
    Driver "scfb"
EndSection
XORG
    elif [ "$display" = fbdev ]; then
        cat > "$xorg/xorg.conf.d/90-lintra-display.conf" <<'XORG'
Section "Device"
    Identifier "Lintra EFI framebuffer"
    Driver "fbdev"
    Option "fbdev" "/dev/fb0"
EndSection
XORG
        printf '[LightDM]\nlogind-check-graphical=false\n' > "$lightdm/lightdm.conf.d/91-lintra-framebuffer.conf"
    else
        cat > "$xorg/xorg.conf.d/90-lintra-display.conf" <<'XORG'
Section "Device"
    Identifier "Lintra virtual display"
    Driver "modesetting"
    Option "kmsdev" "/dev/dri/lintra-display"
    Option "AccelMethod" "none"
    Option "SWcursor" "true"
EndSection
XORG
    fi
    cat > "$lightdm/lightdm.conf.d/90-lintra.conf" <<'LIGHTDM'
[Seat:*]
greeter-session=lightdm-gtk-greeter
user-session=xfce
LIGHTDM
fi

if [ "$display" = kms ] || [ "$display" = wayland ]; then
    install -d /etc/udev/rules.d /etc/modules-load.d
    cat > /etc/udev/rules.d/70-lintra-display.rules <<'RULE'
SUBSYSTEM=="drm", KERNEL=="card[0-9]*", ENV{DEVNAME}=="?*", SUBSYSTEMS=="pci", ATTRS{vendor}=="0x1af4", ATTRS{device}=="0x1050", SYMLINK+="dri/lintra-display", TAG+="mutter-device-preferred-primary"
RULE
    printf '%s\n' virtio_gpu > /etc/modules-load.d/lintra-display.conf
fi

if command -v systemctl >/dev/null 2>&1; then
    install -d "/etc/systemd/system/$service.service.d"
    cat > "/etc/systemd/system/$service.service.d/90-lintra.conf" <<SYSTEMD
[Service]
ExecCondition=/usr/local/libexec/lintra-desktop-media enabled
ExecStartPre=/usr/local/libexec/lintra-desktop-media display $display
ExecStartPost=-/usr/local/libexec/lintra-desktop-media ready $display
SYSTEMD
    if [ "$display" = wayland ]; then
        printf '%s\n' 'EnvironmentFile=/etc/environment.d/90-lintra-graphics.conf' >> "/etc/systemd/system/$service.service.d/90-lintra.conf"
    fi
    systemctl daemon-reload
fi

echo "Installing $name from the guest’s package repositories…"
case "$1" in
    debian|armbian|kali)
        export DEBIAN_FRONTEND=noninteractive
        fb_driver=
        if [ "$display" = fbdev ]; then
            fb_driver=xserver-xorg-video-fbdev
        fi
        if [ "$1" = kali ]; then
            recover_kali_network
            if ! timeout 8 getent ahosts kali.download >/dev/null; then
                case "${3:-}" in
                    ''|*[!0-9.]*) fail "Kali and Lintra could not resolve kali.download. Check the device’s internet connection and try again." ;;
                esac
                printf '%s\n' "Using Lintra’s DNS result for the Kali package mirror."
                hosts_override=$(mktemp)
                trap 'rm -f "$hosts_override"' EXIT
                printf '%s\t%s\n' "$3" kali.download > "$hosts_override"
                cat /etc/hosts >> "$hosts_override"
                chmod 644 "$hosts_override"
            fi
        fi
        run_apt -o Acquire::Retries=3 -o APT::Update::Error-Mode=any update
        run_apt -y -o DPkg::Lock::Timeout=180 -o Acquire::Retries=3 --no-install-recommends install \
            xfce4 xfce4-terminal lightdm lightdm-gtk-greeter xserver-xorg-core \
            xserver-xorg-input-libinput dbus-x11 accountsservice fonts-dejavu-core adwaita-icon-theme ${fb_driver:+"$fb_driver"}
        ;;
    fedora)
        dnf -y --setopt=install_weak_deps=False install \
            xfce4-session xfwm4 xfdesktop xfce4-settings xfce4-panel thunar xfce4-terminal \
            lightdm lightdm-gtk xorg-x11-server-Xorg dbus-x11 dejavu-sans-fonts adwaita-icon-theme
        ;;
    alpine)
        community=$(sed -n 's|^\(https\{0,1\}://[^[:space:]]*/\)main[[:space:]]*$|\1community|p' /etc/apk/repositories | head -n 1)
        [ -n "$community" ] || fail "Enable the community repository for this Alpine release and retry."
        if ! grep -Fxq "$community" /etc/apk/repositories; then
            printf '\n%s\n' "$community" >> /etc/apk/repositories
        fi
        apk add xfce4 xfce4-terminal lightdm lightdm-openrc lightdm-gtk-greeter \
            xorg-server xf86-input-libinput font-dejavu adwaita-icon-theme dbus dbus-openrc elogind elogind-openrc polkit eudev
        if [ ! -S /run/udev/control ]; then
            setup-devd udev
        fi
        rc-update add dbus default
        rc-update add elogind default
        ;;
    centos)
        dnf -y --setopt=install_weak_deps=False install \
            gdm gnome-shell gnome-session nautilus mesa-dri-drivers xorg-x11-server-Xwayland
        ;;
    arch)
        # Arch's rolling repositories require a full upgrade with new packages.
        modprobe virtio_gpu 2>/dev/null || true
        pacman -Syu --needed --noconfirm xfce4 xfce4-terminal lightdm lightdm-gtk-greeter \
            xorg-server xf86-input-libinput ttf-dejavu adwaita-icon-theme
        ;;
    freebsd)
        env ASSUME_ALWAYS_YES=yes pkg install -y xorg-minimal xf86-video-scfb xf86-input-libinput \
            xfce xfce4-terminal lightdm lightdm-gtk-greeter dbus dejavu
        sysrc dbus_enable=YES
        ;;
esac

echo "Starting the graphical login…"
case "$1" in
    alpine)
        cat > /etc/init.d/lintra-desktop <<'OPENRC'
#!/sbin/openrc-run
depend() {
    need dbus elogind
    after udev udev-trigger
}
start() {
    media=/usr/local/libexec/lintra-desktop-media
    "$media" enabled || return 0
    "$media" display kms || return 1
    rc-service lightdm start || return 1
    "$media" ready kms
}
OPENRC
        chmod 755 /etc/init.d/lintra-desktop
        rc-update add lintra-desktop default
        rc-service lintra-desktop start
        ;;
    freebsd)
        cat > /usr/local/etc/rc.d/lintra_desktop <<'RC'
#!/bin/sh
# PROVIDE: lintra_desktop
# REQUIRE: LOGIN dbus
. /etc/rc.subr
name=lintra_desktop
rcvar=lintra_desktop_enable
start_cmd=lintra_desktop_start
stop_cmd=:
lintra_desktop_start() {
    media=/usr/local/libexec/lintra-desktop-media
    "$media" enabled || return 0
    service lightdm onestart || return 1
    "$media" ready scfb
}
load_rc_config "$name"
: "${lintra_desktop_enable:=NO}"
run_rc_command "$1"
RC
        chmod 755 /usr/local/etc/rc.d/lintra_desktop
        sysrc lintra_desktop_enable=YES
        service dbus status >/dev/null 2>&1 || service dbus start
        service lintra_desktop start
        ;;
    *)
        if command -v restorecon >/dev/null 2>&1; then
            restorecon /usr/local/libexec/lintra-desktop-media
        fi
        systemctl daemon-reload
        systemctl add-wants multi-user.target "$service.service"
        systemctl start "$service.service"
        systemctl is-active --quiet "$service.service"
        ;;
esac
