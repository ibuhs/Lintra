#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

if [[ "$(id -u)" != 0 ]]; then
    echo "Run Ubuntu iOS desktop setup with sudo."
    exit 1
fi

. /etc/os-release
if [[ "${ID:-}" != ubuntu || ! "${VERSION_CODENAME:-}" =~ ^(noble|resolute)$ || "$(dpkg --print-architecture)" != arm64 ]]; then
    echo "Ubuntu iOS desktop setup requires Ubuntu 24.04 or 26.04 LTS ARM64."
    exit 1
fi

trap 'echo "Desktop setup stopped. Check the message above and run setup again."' ERR
export DEBIAN_FRONTEND=noninteractive

attach_virtual_display() {
    modprobe virtio_gpu 2>/dev/null || true
    cat > /etc/udev/rules.d/70-ubuntuios-display.rules <<'UDEV'
SUBSYSTEM=="drm", KERNEL=="card[0-9]*", ENV{DEVNAME}=="?*", SUBSYSTEMS=="pci", ATTRS{vendor}=="0x1af4", ATTRS{device}=="0x1050", SYMLINK+="dri/ubuntuios-display", TAG+="mutter-device-preferred-primary"
UDEV
    udevadm control --reload-rules || return 1
    udevadm trigger --subsystem-match=drm || return 1
    udevadm settle --timeout=10 || return 1
    [[ -c /dev/dri/ubuntuios-display ]]
}

configure_display() {
    attach_virtual_display || return 1
    install -d /etc/X11/xorg.conf.d || return 1
    cat > /etc/X11/xorg.conf.d/90-ubuntuios-framebuffer.conf <<'XORG'
Section "Device"
    Identifier "Ubuntu iOS virtual display"
    Driver "modesetting"
    Option "kmsdev" "/dev/dri/ubuntuios-display"
    Option "AccelMethod" "none"
    Option "SWcursor" "true"
EndSection
XORG
}

configure_lightdm_service() {
    install -d /etc/systemd/system/lightdm.service.d
    cat > /etc/systemd/system/lightdm.service.d/90-ubuntuios.conf <<'SYSTEMD'
[Service]
ExecCondition=/bin/sh -c 'udevadm settle --timeout=10; test "$(head -c 1 /dev/disk/by-label/UBUNTUIOSGUI 2>/dev/null)" = 1'
# A transient serial-console error must not stop the graphical login.
ExecStartPost=-/bin/sh -c '(echo; if test -c /dev/dri/ubuntuios-display && grep -qs /dev/dri/ubuntuios-display /etc/X11/xorg.conf.d/90-ubuntuios-framebuffer.conf; then echo Ubuntu iOS virtual display is active.; fi; echo Ubuntu iOS desktop is ready.) >/dev/ttyAMA0'
SYSTEMD
    systemctl daemon-reload
}

configure_wayland() {
    cat > /etc/udev/rules.d/71-ubuntuios-wayland.rules <<'UDEV'
SUBSYSTEM=="drm", ENV{DEVTYPE}=="drm_minor", KERNELS=="simple-framebuffer.0", TAG+="mutter-device-ignore"
UDEV
    attach_virtual_display
    install -d /etc/systemd/system/gdm.service.d /etc/environment.d
    {
        echo 'MUTTER_DEBUG_DISABLE_HW_CURSORS=1'
        # Noble's Mesa rejects this override when Mutter selects a DRM device.
        if [[ "$VERSION_CODENAME" == resolute ]]; then
            echo 'LIBGL_ALWAYS_SOFTWARE=1'
        fi
    } > /etc/environment.d/90-ubuntuios-graphics.conf
    cat > /etc/systemd/system/gdm.service.d/90-ubuntuios.conf <<'SYSTEMD'
[Service]
EnvironmentFile=/etc/environment.d/90-ubuntuios-graphics.conf
ExecCondition=/bin/sh -c 'udevadm settle --timeout=10; test "$(head -c 1 /dev/disk/by-label/UBUNTUIOSGUI 2>/dev/null)" = 1'
ExecStartPost=-/bin/sh -c '(echo; echo Ubuntu iOS virtual display is active.; echo Ubuntu iOS desktop is ready.) >/dev/ttyAMA0'
SYSTEMD
    systemctl daemon-reload
}

select_display_manager() {
    local package="$1"
    # The package config otherwise prefers the value from the existing file.
    printf '%s shared/default-x-display-manager select %s\n' "$package" "$package" | debconf-set-selections &&
        printf '/usr/sbin/%s\n' "$package" > /etc/X11/default-display-manager &&
        dpkg-reconfigure -f noninteractive "$package" && systemctl daemon-reload
}

use_lightdm() {
    systemctl stop gdm.service && systemctl disable gdm.service &&
        select_display_manager lightdm && systemctl add-wants multi-user.target lightdm.service &&
        systemctl start lightdm.service
}

use_noble_wayland() {
    if [[ "$VERSION_CODENAME" != noble || ! -x /usr/sbin/gdm3 || ! -f /usr/share/wayland-sessions/ubuntu.desktop ]]; then
        echo "Install Ubuntu Desktop (GNOME) on Ubuntu 24.04 before switching to Wayland."
        return 1
    fi

    configure_wayland
    systemctl stop lightdm.service
    if select_display_manager gdm3 && systemctl disable lightdm.service &&
       systemctl add-wants multi-user.target gdm.service && systemctl start gdm.service; then
        echo "At the GNOME sign-in screen, select your account and choose Ubuntu from the gear menu."
        return 0
    fi

    echo "Could not start GNOME Display Manager. Restoring LightDM."
    use_lightdm || echo "LightDM could not be restarted. Use the console to check the system journal."
    return 1
}

configure_flathub() {
    echo "Refreshing the Flathub app catalogue…"
    flatpak --system remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo || return 1
    flatpak --system update --appstream --noninteractive flathub
}

# The minimal desktop can select NetworkManager through ubuntu-settings while
# omitting the daemon. Keep the existing interface configuration on networkd.
configure_network() {
    if command -v netplan >/dev/null && ! command -v NetworkManager >/dev/null &&
       [[ "$(netplan get renderer 2>/dev/null)" == NetworkManager ]]; then
        echo "Restoring Ubuntu’s virtual network…"
        netplan set --origin-hint 99-ubuntuios-network renderer=networkd
        netplan generate
        systemctl start systemd-networkd.service
        networkctl reload
    fi
}

update_packages() {
    apt-get -o Acquire::Retries=3 -o APT::Update::Error-Mode=any "$@" update
}

install_packages() {
    apt-get -y -o DPkg::Lock::Timeout=180 -o Acquire::Retries=3 install --no-install-recommends "$@"
}

configure_resize() {
    local media
    media="$(readlink -f /dev/disk/by-label/UBUNTUIOSGUI)"
    [[ -b "$media" ]] || return 1
    if [[ "$VERSION_CODENAME" == noble ]] && ! command -v xrandr >/dev/null; then
        update_packages && install_packages x11-xserver-utils || return 1
    fi

    install -D -m 0755 "$(dirname "$0")/resize-desktop.py" /usr/local/libexec/ubuntuios-resize || return 1
    # Only the read-only setup media is shared with the graphical session.
    cat > /etc/udev/rules.d/99-ubuntuios-setup-media.rules <<'UDEV' || return 1
SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ATTRS{serial}=="UBUNTUIOSGUI", MODE="0644"
UDEV
    udevadm control --reload-rules || return 1
    udevadm trigger --action=change "$media" || return 1
    udevadm settle --timeout=10 || return 1
    [[ "$(stat -c %a "$media")" == 644 ]] || return 1
    install -d /etc/xdg/autostart || return 1
    cat > /etc/xdg/autostart/ubuntuios-resize.desktop <<'DESKTOP' || return 1
[Desktop Entry]
Type=Application
Name=Ubuntu iOS Display Resize
Exec=/usr/local/libexec/ubuntuios-resize
NoDisplay=true
DESKTOP
    echo "Ubuntu iOS automatic display resizing is available."
}

refresh_resolute_indexes_if_needed() {
    if apt-get -s install --no-install-recommends "$@" >/dev/null 2>&1; then
        return 0
    fi

    echo "APT could not resolve the requested packages. Rebuilding the package indexes…"
    apt-get distclean || return 1
    update_packages -o Acquire::PDiffs=false
}

store_packages=(gnome-software gnome-software-plugin-flatpak xdg-desktop-portal-gtk)
if [[ "$VERSION_CODENAME" == resolute ]]; then
    store_packages+=(gnome-software-plugin-deb)
fi

case "${1:-xfce}" in
    store)
        configure_network
        echo "Installing Software from Ubuntu’s package repositories…"
        update_packages
        if [[ -f /usr/share/xsessions/xfce.desktop ]]; then
            store_packages+=(mate-polkit)
        fi
        if [[ "$VERSION_CODENAME" == resolute ]]; then
            refresh_resolute_indexes_if_needed "${store_packages[@]}"
        fi
        install_packages "${store_packages[@]}"
        update_packages
        configure_flathub
        echo "Open Software from Ubuntu’s applications menu. If Software was already running, sign out and back in to load Flathub."
        exit 0
        ;;
    display)
        if [[ "$VERSION_CODENAME" == resolute || "$(cat /etc/X11/default-display-manager 2>/dev/null)" == /usr/sbin/gdm3 ]]; then
            configure_wayland
            echo "Display modes updated. Restart Ubuntu to use the new modes."
            exit 0
        fi
        if ! configure_display; then
            echo "Ubuntu could not find the virtual display. Use a current Ubuntu iOS build and Ubuntu's generic kernel."
            exit 1
        fi
        configure_lightdm_service
        echo "Display modes updated. Restart Ubuntu to use the new modes."
        exit 0
        ;;
    wayland)
        use_noble_wayland
        exit 0
        ;;
    resize)
        configure_resize
        echo "Sign out and back in to enable automatic display resizing."
        exit 0
        ;;
    xfce)
        if [[ "$VERSION_CODENAME" == resolute ]]; then
            echo "Choose Ubuntu Desktop for the 26.04 LTS guest."
            exit 1
        fi
        desktop="Xfce"
        session=xfce
        packages=(xfce4 xfce4-terminal mate-polkit)
        ;;
    gnome)
        desktop="Ubuntu Desktop"
        session=ubuntu-xorg
        packages=(ubuntu-desktop-minimal gnome-terminal libgl1-mesa-dri)
        if [[ "$VERSION_CODENAME" == noble ]]; then
            # Keep the lightweight greeter shared by both environments on 24.04.
            printf '%s\n' \
                'lightdm shared/default-x-display-manager select lightdm' \
                'gdm3 shared/default-x-display-manager select lightdm' | debconf-set-selections
        fi
        ;;
    *)
        echo "Choose Xfce, Ubuntu Desktop, display settings, or the app store."
        exit 1
        ;;
esac

configure_network
echo "Downloading package information for ${desktop}…"
update_packages

if [[ "$VERSION_CODENAME" == resolute ]]; then
    packages=(ubuntu-desktop-minimal ptyxis libgl1-mesa-dri xdg-desktop-portal-gnome)
    refresh_resolute_indexes_if_needed "${packages[@]}" "${store_packages[@]}"
    configure_wayland
    echo "Installing Ubuntu Desktop (Wayland) and the graphical login…"
    install_packages "${packages[@]}"
    # Resolute's greeter can fail to show the login dialog if its logo fails to load.
    printf '%s\n' '[org.gnome.login-screen]' "logo=''" > /usr/share/glib-2.0/schemas/99-ubuntuios-greeter.gschema.override
    glib-compile-schemas /usr/share/glib-2.0/schemas
    configure_network
    systemctl add-wants multi-user.target gdm.service
    systemctl start gdm.service
    systemctl is-active --quiet gdm.service
    if ! install_packages "${store_packages[@]}" || ! configure_flathub; then
        echo "Ubuntu Desktop is ready. To retry the app store, choose Install App Store from Desktop Options."
    fi
    configure_resize || echo "To enable automatic resizing, choose Set Up Display Resizing from Desktop Options."
    exit 0
fi

install -d /etc/X11/xorg.conf.d /etc/lightdm/lightdm.conf.d /etc/lightdm/lightdm-gtk-greeter.conf.d
if ! configure_display; then
    cat > /etc/X11/xorg.conf.d/90-ubuntuios-framebuffer.conf <<'XORG'
Section "Device"
    Identifier "Ubuntu iOS framebuffer"
    Driver "fbdev"
    Option "fbdev" "/dev/fb0"
EndSection
XORG
fi
cat > /etc/lightdm/lightdm.conf.d/90-ubuntuios.conf <<LIGHTDM
[Seat:*]
greeter-session=lightdm-gtk-greeter
user-session=$session
LIGHTDM
cat > /etc/lightdm/lightdm-gtk-greeter.conf.d/90-ubuntuios.conf <<'GREETER'
[greeter]
background=#251918
icon-theme-name=Adwaita
GREETER
configure_lightdm_service

echo "Installing $desktop and the graphical login…"
install_packages "${packages[@]}" "${store_packages[@]}" lightdm lightdm-gtk-greeter accountsservice adwaita-icon-theme dbus-x11 fonts-dejavu-core \
    xserver-xorg-core xserver-xorg-input-libinput xserver-xorg-video-fbdev

configure_network
if [[ -L /etc/systemd/system/multi-user.target.wants/gdm.service ]] || systemctl is-active --quiet gdm.service; then
    use_lightdm
else
    systemctl add-wants multi-user.target lightdm.service
    systemctl start lightdm.service
fi
systemctl is-active --quiet lightdm.service

if ! configure_flathub; then
    echo "To retry Flathub, choose Install App Store from Desktop Options."
fi
configure_resize || echo "To enable automatic resizing, choose Set Up Display Resizing from Desktop Options."
