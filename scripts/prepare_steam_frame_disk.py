#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Prepare a Lintra disk from a local Steam Frame LUN and a bootable FAT image."""

import argparse
import os
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import zlib


SOURCE_SECTOR = 4096
TARGET_SECTOR = 512
GPT_HEADER = struct.Struct("<8sIIIIQQQQ16sQIII")
ESP_TYPE = bytes.fromhex("28732ac11ff8d211ba4b00a0c93ec93b")
REQUIRED_PARTITIONS = {"esp", "rootfs-a", "var-a", "home"}


def read_layout(source):
    size = source.stat().st_size
    if not size or size % SOURCE_SECTOR:
        raise ValueError("The LUN must be a whole 4 KiB-sector raw disk image.")

    with source.open("rb") as disk:
        disk.seek(SOURCE_SECTOR)
        header = bytearray(disk.read(GPT_HEADER.size))
        (magic, revision, header_size, checksum, _, current, backup, first, last,
         disk_id, table_lba, count, entry_size, table_crc) = GPT_HEADER.unpack(header)
        if (magic != b"EFI PART" or revision != 0x10000 or header_size != GPT_HEADER.size
                or current != 1 or backup != size // SOURCE_SECTOR - 1
                or not 2 <= table_lba < first <= last < backup
                or not 1 <= count <= 128 or entry_size != 128):
            raise ValueError("Expected a Steam Frame LUN with a standard 4 KiB GPT.")
        struct.pack_into("<I", header, 16, 0)
        if zlib.crc32(header) != checksum:
            raise ValueError("The source GPT header checksum is invalid.")
        disk.seek(table_lba * SOURCE_SECTOR)
        table = bytearray(disk.read(count * entry_size))
        if len(table) != count * entry_size or zlib.crc32(table) != table_crc:
            raise ValueError("The source GPT partition table checksum is invalid.")

    partitions = {}
    ranges = []
    for offset in range(0, len(table), entry_size):
        part_type = table[offset:offset + 16]
        if not any(part_type):
            continue
        start, end = struct.unpack_from("<QQ", table, offset + 32)
        if not first <= start <= end <= last:
            raise ValueError("A source partition falls outside the usable disk.")
        name = table[offset + 56:offset + 128].decode("utf-16le").rstrip("\0").lower()
        if name in partitions:
            raise ValueError(f"Duplicate source partition label: {name}")
        start_byte = start * SOURCE_SECTOR
        end_byte = (end + 1) * SOURCE_SECTOR
        partitions[name] = (start_byte, end_byte, part_type)
        ranges.append((start_byte, end_byte))
        struct.pack_into("<QQ", table, offset + 32,
                         start_byte // TARGET_SECTOR, end_byte // TARGET_SECTOR - 1)

    if not REQUIRED_PARTITIONS <= partitions.keys() or partitions["esp"][2] != ESP_TYPE:
        raise ValueError("Expected Steam Frame esp, rootfs-A, var-A, and home partitions.")
    ranges.sort()
    if any(left[1] > right[0] for left, right in zip(ranges, ranges[1:])):
        raise ValueError("The source partitions overlap.")
    source_table_sectors = (len(table) + SOURCE_SECTOR - 1) // SOURCE_SECTOR
    front = (table_lba + source_table_sectors) * SOURCE_SECTOR
    back = (source_table_sectors + 1) * SOURCE_SECTOR
    if ranges[0][0] < front or ranges[-1][1] > size - back:
        raise ValueError("A source partition overlaps the GPT metadata.")
    return size, disk_id, table, partitions["esp"][:2], front, back


def write_gpt(disk, size, disk_id, table, front, back):
    table_sectors = (len(table) + TARGET_SECTOR - 1) // TARGET_SECTOR
    last_sector = size // TARGET_SECTOR - 1
    backup_table = last_sector - table_sectors
    first_usable = 2 + table_sectors
    last_usable = backup_table - 1
    padded_table = table.ljust(table_sectors * TARGET_SECTOR, b"\0")

    disk.seek(0)
    disk.write(b"\0" * front)
    disk.seek(size - back)
    disk.write(b"\0" * back)

    mbr = bytearray(TARGET_SECTOR)
    struct.pack_into("<B3sB3sII", mbr, 446, 0, b"\0\x02\0", 0xEE,
                     b"\xff\xff\xff", 1, min(last_sector, 0xFFFFFFFF))
    mbr[510:] = b"\x55\xaa"
    disk.seek(0)
    disk.write(mbr)

    for current, backup, table_lba in ((1, last_sector, 2), (last_sector, 1, backup_table)):
        header = bytearray(GPT_HEADER.pack(
            b"EFI PART", 0x10000, GPT_HEADER.size, 0, 0, current, backup,
            first_usable, last_usable, disk_id, table_lba, len(table) // 128, 128,
            zlib.crc32(table),
        ))
        struct.pack_into("<I", header, 16, zlib.crc32(header))
        disk.seek(current * TARGET_SECTOR)
        disk.write(header.ljust(TARGET_SECTOR, b"\0"))
        disk.seek(table_lba * TARGET_SECTOR)
        disk.write(padded_table)


def prepare(source, esp, output):
    if output.suffix.lower() != ".qcow2":
        raise ValueError("Use a .qcow2 filename for the output disk.")
    if output.exists() or output.is_symlink():
        raise ValueError("The output already exists. Choose a new filename.")
    size, disk_id, table, (start, end), front, back = read_layout(source)
    esp_size = esp.stat().st_size
    with esp.open("rb") as boot:
        sector = boot.read(TARGET_SECTOR)
        if (len(sector) != TARGET_SECTOR or sector[510:] != b"\x55\xaa"
                or struct.unpack_from("<H", sector, 11)[0] != TARGET_SECTOR
                or esp_size % TARGET_SECTOR or esp_size > end - start):
            raise ValueError("Use a 512-byte-sector FAT image that fits the EFI partition.")
        boot.seek(0)
        with tempfile.TemporaryDirectory(prefix=".lintra-steam-", dir=output.parent) as scratch:
            raw = Path(scratch) / "guest.raw"
            result = Path(scratch) / "guest.qcow2"
            subprocess.run(["qemu-img", "convert", "-f", "raw", "-O", "raw",
                            "-S", "4k", source, raw], check=True)
            with raw.open("r+b") as disk:
                write_gpt(disk, size, disk_id, table, front, back)
                disk.seek(start)
                shutil.copyfileobj(boot, disk, length=1024 * 1024)
                remaining = end - start - esp_size
                zeros = bytes(1024 * 1024)
                while remaining:
                    amount = min(len(zeros), remaining)
                    disk.write(zeros[:amount])
                    remaining -= amount
            subprocess.run(["qemu-img", "convert", "-f", "raw", "-O", "qcow2",
                            "-o", "compat=0.10", "-c", raw, result], check=True)
            subprocess.run(["qemu-img", "check", "-f", "qcow2", result], check=True)
            os.link(result, output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lun0", type=Path, help="lun0.img extracted from Valve's QDL archive")
    parser.add_argument("esp", type=Path, help="FAT image containing EFI/BOOT/BOOTAA64.EFI")
    parser.add_argument("output", type=Path, help="new standalone QCOW2 file")
    args = parser.parse_args()
    try:
        if not args.lun0.is_file() or not args.esp.is_file():
            raise ValueError("Both inputs must be regular files.")
        prepare(args.lun0, args.esp, args.output)
    except (OSError, ValueError, subprocess.CalledProcessError, struct.error) as error:
        parser.exit(1, f"Steam Frame disk preparation failed: {error}\n")
    print(args.output)


if __name__ == "__main__":
    main()
