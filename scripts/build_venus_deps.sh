#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
work="${LINTRA_VENUS_WORK:-$repo/work/metal-vulkan}"
target="${1:-macos}"
mkdir -p "$work"
work="$(cd "$work" && pwd)"
prefix="$work/$target-prefix"
mkdir -p "$prefix/lib/pkgconfig"

fetch() {
    local url="$1" sha256="$2" output="$work/$3"
    if ! printf '%s  %s\n' "$sha256" "$output" | shasum -a 256 -c --status 2>/dev/null; then
        curl --fail --location --retry 3 -o "$output.part" "$url"
        printf '%s  %s\n' "$sha256" "$output.part" | shasum -a 256 -c
        mv "$output.part" "$output"
    fi
}

case "$target" in
    macos)
        sdk_name=macosx
        mvk_name=macos
        mvk_platform=macos-arm64_x86_64
        mvk_hash=f95765a6229cb7b915990a2890ce12ebe36a730b021545d3d52ae69ce4c4024e
        ;;
    ios)
        sdk_name=iphoneos
        mvk_name=ios
        mvk_platform=ios-arm64
        mvk_hash=b5d947b1660e6e9fed40b9cd2387e160aaab9e80b775c0cef7e14059405178c1
        ;;
    *)
        echo "Usage: $0 [macos|ios]" >&2
        exit 2
        ;;
esac

revision=dd0652b13e589c4c124ea79123a3adcd85173f4f
fetch "https://codeload.github.com/utmapp/virglrenderer/tar.gz/$revision" \
    9019a8461f12c0e2c6d33d83e16cc47da759ea66175bb1e01232e84044b42231 virglrenderer.tar.gz
fetch "https://github.com/anholt/libepoxy/releases/download/1.5.10/libepoxy-1.5.10.tar.gz" \
    a7ced37f4102b745ac86d6a70a9da399cc139ff168ba6b8002b4d8d43c900c15 libepoxy.tar.gz
fetch "https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.2/MoltenVK-$mvk_name.tar" \
    "$mvk_hash" "MoltenVK-$mvk_name.tar"
tar -xf "$work/virglrenderer.tar.gz" -C "$work"
tar -xf "$work/libepoxy.tar.gz" -C "$work"
patch -d "$work/virglrenderer-$revision" -p1 < "$repo/scripts/patches/virglrenderer-shared-fence-lifetime.patch"
if [[ "$target" == ios ]]; then
    patch -d "$work/virglrenderer-$revision" -p1 < "$repo/scripts/patches/virglrenderer-ios-shared-memory.patch"
fi
mkdir -p "$work/$target"
tar -xf "$work/MoltenVK-$mvk_name.tar" -C "$work/$target"

mvk="$work/$target/MoltenVK/MoltenVK"
mvk_library="$mvk/static/MoltenVK.xcframework/$mvk_platform/libMoltenVK.a"
cp "$mvk_library" "$prefix/lib/libMoltenVK.a"
export SDKROOT="$(xcrun --sdk "$sdk_name" --show-sdk-path)"
export PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig"
unset PKG_CONFIG_PATH

pkg_config="$(command -v pkg-config)"
cross=()
if [[ "$target" == ios ]]; then
    compiler="$(xcrun --sdk "$sdk_name" --find clang)"
    archiver="$(xcrun --sdk "$sdk_name" --find ar)"
    cross_file="$work/venus-ios.meson"
    cat > "$cross_file" <<EOF
[binaries]
c = ['$compiler', '-target', 'arm64-apple-ios17.0', '-isysroot', '$SDKROOT']
objc = ['$compiler', '-target', 'arm64-apple-ios17.0', '-isysroot', '$SDKROOT']
ar = '$archiver'
pkg-config = '$pkg_config'

[properties]
needs_exe_wrapper = true

[host_machine]
system = 'darwin'
subsystem = 'ios'
kernel = 'xnu'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
EOF
    cross=(--cross-file "$cross_file")
fi

if ! python3 -c 'import yaml' >/dev/null 2>&1; then
    python3 -m pip install --disable-pip-version-check --target "$work/build-python" 'PyYAML==6.0.3'
    export PYTHONPATH="$work/build-python${PYTHONPATH:+:$PYTHONPATH}"
fi

cat > "$prefix/lib/pkgconfig/vulkan.pc" <<EOF
Name: Vulkan
Description: MoltenVK static Apple Vulkan implementation
Version: 1.4.357
Libs: -L"${prefix}/lib" -lMoltenVK
Cflags: -I"${mvk}/include"
EOF

build() {
    local name="$1" source="$2"
    shift 2
    local build_dir="$work/build-$name-$target"
    local setup=()
    if [[ -f "$build_dir/meson-private/coredata.dat" ]]; then
        setup=(--reconfigure)
    fi
    meson setup ${setup[@]+"${setup[@]}"} ${cross[@]+"${cross[@]}"} "$build_dir" "$source" \
        --prefix "$prefix" --libdir lib --buildtype release --default-library static "$@"
    meson compile -C "$build_dir"
    meson install -C "$build_dir"
}

build epoxy "$work/libepoxy-1.5.10" -Dglx=no -Degl=no -Dx11=false -Dtests=false
build venus "$work/virglrenderer-$revision" '-Dplatforms=[]' -Dvenus=true \
    -Dvulkan-dload=false -Drender-server-mode=thread -Drender-server-worker=thread \
    -Dvtest=false -Dtests=false
echo "Venus and MoltenVK built for $target in $prefix"
