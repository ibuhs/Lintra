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
chpasswd:
  expire: false
  users:
    - name: ubuntu
      type: hash
      password: '""" + "UBUNTUIOS_PASSWORD_HASH_" + ("X" * 82) + """'
""")
PYTHON
hdiutil makehybrid -iso -joliet -default-volume-name cidata -o "$seed_dir/Seed.iso" "$seed_dir/files" >/dev/null
mv "$seed_dir/Seed.iso" Resources/Seed.iso

if [[ ! -f ios/deps/lib/libslirp.a ]]; then
    bash scripts/build_ios_deps.sh
fi
if [[ ! -f ios/deps/StikJIT.xcframework/ios-arm64/StikJIT.framework/StikJIT ]]; then
    curl --fail --location --retry 3 --output work/StikJIT.xcframework.zip \
        https://github.com/StikDebug/StikJIT/releases/download/2.0.1/StikJIT.xcframework.zip
    printf '%s  %s\n' c376687326a785f5ed1da8caca08adc709b56919019dd751bca059b92b175d95 \
        work/StikJIT.xcframework.zip | shasum -a 256 -c
    ditto -x -k work/StikJIT.xcframework.zip ios/deps
fi
make ios-lib
xcodegen generate --spec project.yml
