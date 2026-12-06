#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

[ "$(id -un)" = steamos ] || fail "Run this as steamos in the Steam Frame OS console."
grep -Eq '^VARIANT_ID=("vr"|vr)$' /usr/lib/os-release ||
    fail "This setup requires Steam Frame OS."

archive=/usr/lib/steam/steam.tar.zst
data="$HOME/.local/share"
client="$data/Steam"
links="$HOME/.steam"

mkdir -p -- "$data" "$links"
for name in steam root; do
    link="$links/$name"
    if [ -e "$link" ] && { [ ! -L "$link" ] || [ "$(realpath -- "$link")" != "$client" ]; }; then
        fail "$link already points to an existing Steam installation. Its files were kept."
    fi
done
[ ! -L "$client" ] || fail "$client is already set up as a link. Its target was kept."

if [ ! -x "$client/steamrtarm64/steam" ]; then
    [ -r "$archive" ] || fail "The bundled Steam client is missing."
    available=$(df -Pk -- "$data" | awk 'NR == 2 {print $4}')
    [ "$available" -ge 3145728 ] || fail "Free at least 3 GiB in the SteamOS home partition."

    stage=$(mktemp -d "$data/.lintra-steam.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    trap 'exit 1' HUP INT TERM
    printf '%s\n' "Unpacking the bundled Steam client…"
    tar --zstd -xf "$archive" -C "$stage"
    [ -x "$stage/steamrtarm64/steam" ] || fail "The archive did not contain the ARM64 Steam client."

    # Keep any files created by an earlier Steam launch.
    mv -T --no-clobber -- "$stage" "$client"
    if [ -d "$stage" ]; then
        [ -d "$client" ] && [ ! -L "$client" ] ||
            fail "Steam's data path changed during setup."
        cp -an -- "$stage/." "$client/"
    fi
fi

test -x "$client/steamrtarm64/steam" || fail "The ARM64 Steam client is unavailable."
sdk="$client/linuxarm64"
if [ ! -x "$sdk/steam-launch-wrapper" ]; then
    sdk="$client/steamrtarm64"
fi
[ -x "$sdk/steam-launch-wrapper" ] || fail "Steam's ARM64 game launch wrapper is unavailable."
if [ ! -x "$links/sdkarm64/steam-launch-wrapper" ]; then
    if [ -e "$links/sdkarm64" ] && [ ! -L "$links/sdkarm64" ]; then
        fail "$links/sdkarm64 already exists. Its files were kept."
    fi
    ln -sfnT -- "$sdk" "$links/sdkarm64"
fi
for name in steam root; do
    ln -sfnT -- "$client" "$links/$name"
done
for alias in "binarm64:steamrtarm64" "sdk32:linux32" "sdk64:linux64" "bin32:ubuntu12_32" "bin64:ubuntu12_64"; do
    target="$client/${alias#*:}"
    link="$links/${alias%%:*}"
    if [ -d "$target" ] && [ ! -e "$link" ] && [ ! -L "$link" ]; then
        ln -sT -- "$target" "$link"
    fi
done
printf '%s\n' "Steam client setup complete. Open Steam in Plasma."
