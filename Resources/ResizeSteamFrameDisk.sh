#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
set -eu
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

[ "$#" -eq 0 ] || fail "Usage: sudo sh ResizeSteamFrameDisk.sh"
[ "$(id -u)" -eq 0 ] || fail "Run the Steam Frame storage setup with sudo."
if ! grep -Eq '^ID=(steamos|"steamos")$' /usr/lib/os-release ||
    ! grep -Eq '^VARIANT_ID=(vr|"vr")$' /usr/lib/os-release; then
    fail "This storage setup requires Steam Frame OS."
fi
for tool in findmnt lsblk blkid blockdev flock partx sfdisk dumpe2fs resize2fs; do
    command -v "$tool" >/dev/null || fail "Steam Frame storage setup requires $tool."
done

exec 9>/run/lock/lintra-steam-frame-storage.lock
flock -n 9 || fail "Steam Frame storage setup is already running."

home_uuid=720064ce-c0a6-4107-b9f3-1cbf9ff7702d
home_start=43782144
home=$(findmnt --noheadings --evaluate --output SOURCE --mountpoint /home) ||
    fail "The Steam Frame /home partition is not mounted."
home=$(readlink -f -- "$home")
disk=$(lsblk --noheadings --nodeps --paths --output PKNAME "$home")
[ -b "$disk" ] && [ "$home" = "${disk}p8" ] &&
    [ "$(lsblk --noheadings --nodeps --raw --output SERIAL "$disk")" = UBUNTUIOS00 ] ||
    fail "/home is not partition 8 of the Lintra boot disk."
root=$(findmnt --noheadings --evaluate --output SOURCE --mountpoint /)
root=$(readlink -f -- "${root%%\[*}")
case $root in
    "${disk}p4"|"${disk}p5") ;;
    *) fail "Steam Frame OS must be booted from the same disk as /home." ;;
esac
mount_options=$(findmnt --noheadings --output OPTIONS --mountpoint /home)
case ,$mount_options, in
    *,rw,*) ;;
    *) fail "Mount /home read-write and run the storage setup again." ;;
esac
home_sysfs=/sys/class/block/${home##*/}
validate_home() {
    [ "$(findmnt --noheadings --output FSTYPE --mountpoint /home)" = ext4 ] &&
        [ "$(blkid -s PARTUUID -o value "$home")" = "$home_uuid" ] &&
        [ "$(cat "$home_sysfs/start")" = "$home_start" ] ||
        fail "The mounted Steam Frame /home is not the expected ext4 partition."
}
validate_home

sector_size=$(blockdev --getss "$disk")
[ "$sector_size" -eq 512 ] || fail "The Lintra boot disk must use 512-byte sectors."
disk_bytes=$(blockdev --getsize64 "$disk")
disk_last_lba=$((disk_bytes / sector_size - 1))

read_gpt_bounds() {
    # The GPT header stores the backup, first usable and last usable LBAs as
    # little-endian uint64s beginning 32 bytes into logical sector 1.
    fields=$(od --endian=little -An -v -tu8 -w24 -j544 -N24 -- "$disk") ||
        fail "Could not read the Steam Frame GPT."
    read -r backup_lba first_lba last_lba <<EOF
$fields
EOF
    [ "$backup_lba" -le "$disk_last_lba" ] && [ "$last_lba" -lt "$backup_lba" ] &&
        [ "$first_lba" -gt 1 ] && [ "$first_lba" -le "$home_start" ] &&
        [ "$last_lba" -ge "$home_start" ] ||
        fail "The Steam Frame GPT has invalid usable sector bounds."
}

read_partitions() {
    partx --raw --noheadings --output NR,START,SECTORS,UUID,SCHEME,NAME "$disk"
}

home_partition_sectors() {
    printf '%s\n' "$partitions" | awk -v start="$home_start" -v id="$home_uuid" -v last="$last_lba" '
        $1 !~ /^[1-8]$/ || seen[$1]++ || $2 !~ /^[0-9]+$/ ||
            $3 !~ /^[0-9]+$/ || $3 == 0 || $5 != "gpt" { exit 1 }
        $1 < 8 && $2 + $3 > start { exit 1 }
        $1 == 8 {
            if ($2 != start || tolower($4) != id || $6 != "home" || $2 + $3 - 1 > last)
                exit 1
            sectors = $3
        }
        END {
            if (NR != 8 || !sectors) exit 1
            print sectors
        }'
}

read_gpt_bounds
partitions=$(read_partitions) || fail "Could not read the Steam Frame partition table."
current_sectors=$(home_partition_sectors) ||
    fail "The known Steam Frame home partition must be the last partition on the disk."
live_bytes=$(blockdev --getsize64 "$home")
[ "$live_bytes" -gt 0 ] && [ "$live_bytes" -le "$((current_sectors * sector_size))" ] ||
    fail "The active /home partition is larger than its GPT entry."

if [ "$backup_lba" -lt "$disk_last_lba" ] ||
    [ "$current_sectors" -lt "$((last_lba - home_start + 1))" ]; then
    backup=/var/lib/lintra/steam-frame-home.gpt
    install -d -m 0755 "${backup%/*}"
    if [ ! -s "$backup" ]; then
        backup_stage=$(mktemp "$backup.XXXXXX")
        trap 'rm -f -- "$backup_stage"' EXIT
        sfdisk --dump "$disk" >"$backup_stage" || fail "Could not back up the Steam Frame GPT."
        mv -- "$backup_stage" "$backup"
        trap - EXIT
    fi
    sync

    if [ "$backup_lba" -lt "$disk_last_lba" ]; then
        sfdisk --no-reread --no-tell-kernel --lock=yes --relocate gpt-bak-std "$disk" ||
            fail "Could not move the Steam Frame backup GPT to the end of the disk."
        read_gpt_bounds
        [ "$backup_lba" -eq "$disk_last_lba" ] && [ "$(read_partitions)" = "$partitions" ] ||
            fail "The backup GPT move did not preserve the original partition table."
    fi
    target_sectors=$((last_lba - home_start + 1))
    if [ "$target_sectors" -gt "$current_sectors" ]; then
        printf 'size=%s\n' "$target_sectors" |
            sfdisk --no-reread --no-tell-kernel --lock=yes -N 8 "$disk" ||
            fail "Could not extend the Steam Frame /home partition."
        before=$(printf '%s\n' "$partitions" | awk '{$3 = ($1 == 8 ? "" : $3); print}')
        partitions=$(read_partitions) || fail "Could not verify the updated partition table."
        after=$(printf '%s\n' "$partitions" | awk '{$3 = ($1 == 8 ? "" : $3); print}')
        [ "$before" = "$after" ] && [ "$(home_partition_sectors)" = "$target_sectors" ] ||
            fail "The updated partition table has unexpected changes."
        current_sectors=$target_sectors
    fi
    sync
fi

partition_bytes=$((current_sectors * sector_size))
if [ "$live_bytes" -ne "$partition_bytes" ]; then
    if ! partx --update --nr 8 "$disk" ||
        [ "$(blockdev --getsize64 "$home")" -ne "$partition_bytes" ]; then
        fail "Restart Steam Frame OS, then run storage setup again to grow the /home filesystem."
    fi
    validate_home
fi

ext4_geometry() {
    metadata=$(dumpe2fs -h "$home" 2>/dev/null) || return 1
    printf '%s\n' "$metadata" | awk '
        /^Block count:/ { blocks = $3 }
        /^Block size:/ { size = $3 }
        END {
            if (blocks !~ /^[0-9]+$/ || blocks == 0 ||
                size !~ /^(1024|2048|4096|8192|16384|32768|65536)$/) exit 1
            print blocks, size
        }'
}

geometry=$(ext4_geometry) || fail "Could not read the /home ext4 filesystem size."
read -r blocks block_size <<EOF
$geometry
EOF
target_blocks=$((partition_bytes / block_size))
[ "$blocks" -le "$target_blocks" ] || fail "The /home filesystem is larger than its active partition."
if [ "$blocks" -lt "$target_blocks" ]; then
    resize2fs "$home" || fail "Could not grow the Steam Frame /home filesystem."
    sync
    [ "$(ext4_geometry)" = "$target_blocks $block_size" ] ||
        fail "The ext4 filesystem did not reach the new partition size."
fi

df -h -- /home
