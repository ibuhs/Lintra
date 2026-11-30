#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu

case "${1:-}" in
    enabled)
        if [ "$(uname -s)" = FreeBSD ]; then
            volume=/dev/iso9660/UBUNTUIOSGUI
        else
            udevadm settle --timeout=10 || true
            volume=/dev/disk/by-label/UBUNTUIOSGUI
        fi
        test "$(head -c 1 "$volume" 2>/dev/null)" = 1
        ;;
    display)
        if [ "$2" = fbdev ]; then
            test -c /dev/fb0
            exit
        fi
        modprobe virtio_gpu 2>/dev/null || true
        udevadm control --reload-rules
        udevadm trigger --subsystem-match=drm
        udevadm settle --timeout=10
        test -c /dev/dri/lintra-display
        ;;
    ready)
        if [ "$2" != wayland ]; then
            for retry in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
                [ -S /tmp/.X11-unix/X0 ] && break
                sleep 1
            done
            test -S /tmp/.X11-unix/X0
        fi
        if [ "$2" = scfb ]; then
            console=/dev/ttyu0
        else
            console=/dev/ttyAMA0
        fi
        if [ -c "$console" ]; then
            {
                if [ "$2" = kms ] || [ "$2" = wayland ]; then printf '\nLintra virtual display is active.\n'; fi
                printf '\nLintra desktop is ready.\n'
            } > "$console"
        fi
        ;;
    *) exit 1 ;;
esac
