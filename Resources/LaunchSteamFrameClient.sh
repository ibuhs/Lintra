#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu

steam="$HOME/.local/share/Steam"
graphics=/var/lib/lintra/lintra-gl
helpers="$HOME/.local/share/lintra-steam/bin"

if [ "$(id -un)" != steamos ] || [ ! -x "$steam/steamrtarm64/steam" ]; then
    echo "Set up the ARM64 Steam client first and launch it as steamos." >&2
    exit 1
fi

install -d -m 0700 "$helpers"
helper=$(mktemp "$helpers/.taskset.XXXXXX")
cat >"$helper" <<'TASKSET'
#!/bin/sh
# The Steam Frame's WebHelper requests CPUs 2–6. Keep the inherited affinity
# when that mask is unavailable on a guest with fewer virtual CPUs.
if [ "$#" -ge 2 ] && [ "$1" = 0x7c ]; then
    /usr/bin/taskset -p "$1" "$$" >/dev/null 2>&1 || :
    shift
    exec "$@"
fi
exec /usr/bin/taskset "$@"
TASKSET
chmod 0755 "$helper"
mv -f -- "$helper" "$helpers/taskset"

export PATH="$helpers:$PATH"
export LD_LIBRARY_PATH="$graphics/lib:$steam/steamrtarm64${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LIBGL_DRIVERS_PATH="$graphics/lib/dri"
export LIBGL_ALWAYS_SOFTWARE=1 LP_NUM_THREADS=1
if [ -r "$graphics/vulkan/lvp_icd.json" ]; then
    export VK_DRIVER_FILES="$graphics/vulkan/lvp_icd.json"
fi

cd "$steam"
# Steam Frame's user session can inherit a single-CPU mask even in Lintra's
# two-vCPU mode. Let Steam and its WebHelper processes use both virtual CPUs.
if read -r online </sys/devices/system/cpu/online && [ "$online" = "0-1" ]; then
    /usr/bin/taskset -pc "$online" "$$" >/dev/null 2>&1 || :
fi
exec /usr/bin/steam -vrdisable -cef-disable-gpu "$@"
