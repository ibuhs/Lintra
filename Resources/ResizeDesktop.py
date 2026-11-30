#!/usr/bin/python3
# SPDX-License-Identifier: GPL-2.0-or-later

import mmap
import os
import re
import subprocess
import time


MEDIA = "/dev/disk/by-label/UBUNTUIOSGUI"
BLOCK_SIZE = 4096
REQUEST = re.compile(rb"ubuntuios resize ([0-9a-f-]{36}) ([0-9]{1,4}) ([0-9]{1,4})\n")


def resize_x11(width, height):
    state = subprocess.check_output(["xrandr", "--query"], text=True, timeout=5)
    output = re.search(r"^(Virtual-\d+) connected\b", state, re.MULTILINE)
    if not output:
        return False
    subprocess.run(
        ["xrandr", "--output", output[1], "--mode", f"{width}x{height}", "--rotate", "normal"],
        check=True, timeout=5,
    )
    return True


def resize_wayland(width, height):
    from gi.repository import Gio, GLib

    name = "org.gnome.Mutter.DisplayConfig"
    display = Gio.DBusProxy.new_for_bus_sync(
        Gio.BusType.SESSION, Gio.DBusProxyFlags.DO_NOT_AUTO_START, None,
        name, "/org/gnome/Mutter/DisplayConfig", name, None,
    )
    serial, monitors, logical, _ = display.call_sync("GetCurrentState", None, 0, 5000, None).unpack()
    if len(monitors) != 1:
        return False
    spec, modes, _ = monitors[0]
    mode = next((mode for mode in modes if mode[1:3] == (width, height)), None)
    if mode is None:
        return False
    scale = logical[0][2] if logical and logical[0][2] in mode[5] else 1.0
    layout = [(0, 0, scale, 0, True, [(spec[0], mode[0], {})])]
    # Apply temporarily so manual settings in the guest remain available.
    parameters = GLib.Variant("(uua(iiduba(ssa{sv}))a{sv})", (serial, 1, layout, {}))
    display.call_sync("ApplyMonitorsConfig", parameters, 0, 10000, None)
    return True


def main():
    session = os.environ.get("XDG_SESSION_TYPE")
    if session not in ("wayland", "x11"):
        return
    resize = resize_wayland if session == "wayland" else resize_x11

    # Read the ISO system area directly so Linux does not reuse a cached block
    # after the host changes it. The buffer must be aligned for O_DIRECT.
    descriptor = os.open(MEDIA, os.O_RDONLY | os.O_DIRECT)
    last_request = None
    attempts = 0
    with mmap.mmap(-1, BLOCK_SIZE) as data:
        while True:
            time.sleep(1)
            try:
                size = os.preadv(descriptor, [data], BLOCK_SIZE)
            except OSError:
                return
            match = REQUEST.match(data) if size == BLOCK_SIZE else None
            if not match:
                continue
            request = match[1]
            if request != last_request:
                last_request = request
                attempts = 0
            if attempts >= 8:
                continue
            attempts += 1
            try:
                if resize(int(match[2]), int(match[3])):
                    attempts = 8
            except Exception as error:
                if attempts == 8:
                    print(f"Ubuntu iOS display resize failed: {error}", flush=True)


if __name__ == "__main__":
    main()
