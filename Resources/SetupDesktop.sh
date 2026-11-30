#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

if [[ "$(id -u)" != 0 ]]; then
    echo "Run Ubuntu iOS desktop setup with sudo."
    exit 1
fi

. /etc/os-release
if [[ "${ID:-}" != ubuntu || "${VERSION_CODENAME:-}" != noble || "$(dpkg --print-architecture)" != arm64 ]]; then
    echo "Ubuntu iOS desktop setup requires Ubuntu 24.04 LTS ARM64."
    exit 1
fi

trap 'echo "Desktop setup stopped. Check the message above and run setup again."' ERR
export DEBIAN_FRONTEND=noninteractive

case "${1:-xfce}" in
    xfce)
        desktop="Xfce"
        session=xfce
        packages=(xfce4 xfce4-terminal)
        ;;
    gnome)
        desktop="Ubuntu Desktop"
        session=ubuntu-xorg
        packages=(ubuntu-desktop-minimal gnome-terminal libgl1-mesa-dri)
        # Keep the lightweight greeter shared by both environments.
        printf '%s\n' \
            'lightdm shared/default-x-display-manager select lightdm' \
            'gdm3 shared/default-x-display-manager select lightdm' | debconf-set-selections
        ;;
    *)
        echo "Choose either Xfce or Ubuntu Desktop."
        exit 1
        ;;
esac

echo "Downloading package information for $desktop…"
apt-get -o Acquire::Retries=3 -o APT::Update::Error-Mode=any update

install -d /etc/X11/xorg.conf.d /etc/lightdm/lightdm.conf.d /etc/lightdm/lightdm-gtk-greeter.conf.d /etc/systemd/system/lightdm.service.d
cat > /etc/X11/xorg.conf.d/90-ubuntuios-framebuffer.conf <<'XORG'
Section "Device"
    Identifier "Ubuntu iOS framebuffer"
    Driver "fbdev"
    Option "fbdev" "/dev/fb0"
EndSection
XORG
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
cat > /etc/systemd/system/lightdm.service.d/90-ubuntuios.conf <<'SYSTEMD'
[Service]
ExecCondition=/bin/sh -c 'udevadm settle --timeout=10; test "$(head -c 1 /dev/disk/by-label/UBUNTUIOSGUI 2>/dev/null)" = 1'
ExecStartPost=/bin/sh -c '(echo; echo Ubuntu iOS desktop is ready.) >/dev/ttyAMA0'
SYSTEMD
systemctl daemon-reload

echo "Installing $desktop and the graphical login…"
apt-get -y -o DPkg::Lock::Timeout=180 -o Acquire::Retries=3 install --no-install-recommends \
    "${packages[@]}" lightdm lightdm-gtk-greeter accountsservice adwaita-icon-theme dbus-x11 fonts-dejavu-core \
    xserver-xorg-core xserver-xorg-input-libinput xserver-xorg-video-fbdev

systemctl add-wants multi-user.target lightdm.service
systemctl start lightdm.service
systemctl is-active --quiet lightdm.service
