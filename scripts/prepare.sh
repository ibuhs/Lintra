#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."

for tool in xcodegen brew python3 hdiutil; do
    command -v "$tool" >/dev/null || { echo "Install $tool before building." >&2; exit 1; }
done

qemu_data="$(brew --prefix qemu)/share/qemu"
mkdir -p Resources/Firmware work ios/deps
cp "$qemu_data/edk2-aarch64-code.fd" Resources/Firmware/code.fd
cp "$qemu_data/edk2-arm-vars.fd" Resources/Firmware/vars-template.fd
cp "$qemu_data/edk2-licenses.txt" Resources/Firmware/

seed_dir="$(mktemp -d "$PWD/work/seed.XXXXXX")"
trap 'rm -rf "$seed_dir"' EXIT
mkdir "$seed_dir/files"
python3 - "$seed_dir/files" <<'PYTHON'
import pathlib
import sys

directory = pathlib.Path(sys.argv[1])
(directory / "meta-data").write_text("instance-id: ubuntuios\nlocal-hostname: ubuntuios\n")
(directory / "user-data").write_text("""#cloud-config
disable_root: true
ssh_pwauth: false
system_info:
  default_user:
    name: 'UBUNTUIOS_LOGIN_USER'
chpasswd:
  expire: false
  users:
    - name: 'UBUNTUIOS_LOGIN_USER'
      type: hash
      password: '""" + "UBUNTUIOS_PASSWORD_HASH_" + ("X" * 82) + """'
# UBUNTUIOS_ADMIN_SETUP_""" + ("X" * 420) + "\n")
PYTHON
hdiutil makehybrid -iso -joliet -default-volume-name cidata -o "$seed_dir/Seed.iso" "$seed_dir/files" >/dev/null
mv "$seed_dir/Seed.iso" Resources/Seed.iso
mkdir "$seed_dir/desktop"
cp Resources/SetupDesktop.sh "$seed_dir/desktop/setup.sh"
cp Resources/SetupGuestDesktop.sh "$seed_dir/desktop/setup-guest.sh"
cp Resources/GuestDesktopMedia.sh "$seed_dir/desktop/guest-desktop-media.sh"
cp Resources/RenameGuestAccount.sh "$seed_dir/desktop/rename-account.sh"
cp Resources/ResizeDesktop.py "$seed_dir/desktop/resize-desktop.py"
hdiutil makehybrid -iso -joliet -default-volume-name UBUNTUIOSGUI -o "$seed_dir/Desktop.iso" "$seed_dir/desktop" >/dev/null
python3 - "$seed_dir/Desktop.iso" Resources/ResizeSteamFrameDisk.sh <<'PYTHON'
from pathlib import Path
import io
import sys
import tarfile

sector = 4096
script = Path(sys.argv[2]).read_bytes()
archive = io.BytesIO()
entry = tarfile.TarInfo("resize-steam-frame-disk.sh")
entry.size = len(script)
with tarfile.open(fileobj=archive, mode="w", format=tarfile.USTAR_FORMAT) as tar:
    tar.addfile(entry, io.BytesIO(script))
if not script or len(archive.getbuffer()) > 6 * sector:
    raise SystemExit("SteamOS resize helper does not fit in the setup disk system area")
with open(sys.argv[1], "r+b") as disk:
    # Sectors 0 and 1 contain the desktop flag and display resize record.
    disk.seek(2 * sector)
    disk.write(archive.getbuffer())
PYTHON
mv "$seed_dir/Desktop.iso" Resources/Desktop.iso

if [[ ! -f ios/deps/lib/libslirp.a || ! -f ios/deps/lib/liblzma.a ||
      scripts/patches/libslirp-defer-tcp-read.patch -nt ios/deps/lib/libslirp.a ]]; then
    bash scripts/build_ios_deps.sh
fi
if [[ ! -f ios/deps/StikJIT.xcframework/ios-arm64/StikJIT.framework/StikJIT ]]; then
    curl --fail --location --retry 3 --output work/StikJIT.xcframework.zip \
        https://github.com/StikDebug/StikJIT/releases/download/2.0.1/StikJIT.xcframework.zip
    printf '%s  %s\n' c376687326a785f5ed1da8caca08adc709b56919019dd751bca059b92b175d95 \
        work/StikJIT.xcframework.zip | shasum -a 256 -c
    ditto -x -k work/StikJIT.xcframework.zip ios/deps
fi
if [[ ! -f ios/deps/idevice/libidevice_ffi.a || ! -f ios/deps/idevice/module.modulemap ]]; then
    curl --fail --location --retry 3 --output work/stikjit-source.tar.gz \
        https://codeload.github.com/StikDebug/StikJIT/tar.gz/refs/tags/2.0.1
    printf '%s  %s\n' 7fb76ab01cc9ba11ba4df900910781bb3bf1f26dc8255e767bd8b3fb203c6bf5 \
        work/stikjit-source.tar.gz | shasum -a 256 -c
    mkdir -p ios/deps/idevice
    tar -xzf work/stikjit-source.tar.gz -C ios/deps/idevice --strip-components 2 \
        StikJIT-2.0.1/idevice/idevice.h \
        StikJIT-2.0.1/idevice/libidevice_ffi.a \
        StikJIT-2.0.1/idevice/module.modulemap
fi
make ios-lib
xcodegen generate --spec project.yml
xcodegen generate --spec project-local.yml
