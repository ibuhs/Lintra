#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
# Cross-compile libffi + glib + libslirp for arm64-apple-ios into ios/deps/,
# for the ARM64 VM.
set -euo pipefail

export PATH="/opt/homebrew/bin:$HOME/.cargo/bin:$PATH"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DEPS="$(mktemp -d /private/tmp/ubuntuios-deps.XXXXXX)"
DL="$ROOT/work/dependency-downloads"
SRC="$WORK_DEPS/src"
PREFIX="$WORK_DEPS/sysroot"
OUT_DEPS="${UBUNTUIOS_DEPS_DESTINATION:-$ROOT/ios/deps}"
LOGS="$ROOT/work/dependency-logs"

cleanup() {
    for log in "$WORK_DEPS"/*.log; do
        if [[ -f "$log" ]]; then cp "$log" "$LOGS/"; fi
    done
    rm -rf "$WORK_DEPS"
}
trap cleanup EXIT
mkdir -p "$DL" "$SRC" "$PREFIX" "$LOGS" "$OUT_DEPS/lib" "$OUT_DEPS/include"

ARCH=arm64
SDK=iphoneos
SDKMINVER=17.0
NCPU="$(sysctl -n hw.ncpu)"
SDKROOT="$(xcrun --sdk $SDK --show-sdk-path)"
CFLAGS_TARGET="-target $ARCH-apple-ios$SDKMINVER"

export CC="$(xcrun --sdk $SDK --find clang) $CFLAGS_TARGET"
export CXX="$(xcrun --sdk $SDK --find clang++) $CFLAGS_TARGET"
export OBJCC="$(xcrun --sdk $SDK --find clang)"
export AR="$(xcrun --sdk $SDK --find ar)"
export NM="$(xcrun --sdk $SDK --find nm)"
export RANLIB="$(xcrun --sdk $SDK --find ranlib)"
export STRIP="$(xcrun --sdk $SDK --find strip)"

export CFLAGS="-arch $ARCH -isysroot $SDKROOT -I$PREFIX/include $CFLAGS_TARGET -O2"
export CXXFLAGS="$CFLAGS"
export CPPFLAGS="-arch $ARCH -isysroot $SDKROOT -I$PREFIX/include $CFLAGS_TARGET"
export OBJCFLAGS="$CFLAGS"
export LDFLAGS="-arch $ARCH -isysroot $SDKROOT -L$PREFIX/lib $CFLAGS_TARGET"

export PKG_CONFIG="$(command -v pkg-config)"
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig:$PREFIX/share/pkgconfig"
unset PKG_CONFIG_PATH

FFI_URL="https://github.com/libffi/libffi/releases/download/v3.5.0/libffi-3.5.0.tar.gz"
GLIB_URL="https://download.gnome.org/sources/glib/2.83/glib-2.83.0.tar.xz"
XZ_URL="https://github.com/tukaani-project/xz/releases/download/v5.8.4/xz-5.8.4.tar.xz"
SLIRP_URL="https://github.com/utmapp/libslirp/releases/download/v4.9.1-release-mirror/libslirp-v4.9.1.tar.gz"

fetch_unpack() {
    local url="$1" digest="$2" fname
    fname="$(basename "$url")"
    if ! printf '%s  %s\n' "$digest" "$DL/$fname" | shasum -a 256 -c --status 2>/dev/null; then
        echo "[fetch] $fname"
        curl --fail --location --retry 3 -o "$DL/$fname.part" "$url"
        printf '%s  %s\n' "$digest" "$DL/$fname.part" | shasum -a 256 -c
        mv "$DL/$fname.part" "$DL/$fname"
    fi
    tar -xf "$DL/$fname" -C "$SRC"
}

fetch_unpack "$FFI_URL" 8c72678628a5dd8782f08ad421d5a441e42c1c5c1b33e0bc211cbfcf1f3b3978
fetch_unpack "$GLIB_URL" a07d9e1a57a4279c5ece71c26dc44eea12bd518ea9ff695d53e722997032b614
fetch_unpack "$XZ_URL" 4ce24038fd4221e0d13bc1a2de7a4db56e90b92b3bf75321f6c14be73f65de4b
fetch_unpack "$SLIRP_URL" 3970542143b7c11e6a09a4d2b50f30a133473c41f15ed0bdcc3b7a1c450d9a5c

meson_quote() { echo "'$(echo $* | sed "s/ /','/g")'"; }

gen_cross() {
    local cross="$1" system="$2"
    cat > "$cross" <<EOF
[properties]
needs_exe_wrapper = true
[built-in options]
c_args = [$(meson_quote $CFLAGS)]
cpp_args = [$(meson_quote $CXXFLAGS)]
objc_args = [$(meson_quote $OBJCFLAGS)]
objcpp_args = [$(meson_quote $OBJCFLAGS)]
c_link_args = [$(meson_quote $LDFLAGS)]
cpp_link_args = [$(meson_quote $LDFLAGS)]
objc_link_args = [$(meson_quote $LDFLAGS)]
objcpp_link_args = [$(meson_quote $LDFLAGS)]
[binaries]
c = [$(meson_quote $CC)]
cpp = [$(meson_quote $CXX)]
objc = [$(meson_quote $OBJCC)]
objcpp = [$(meson_quote $OBJCC)]
ar = ['$AR']
nm = ['$NM']
ranlib = ['$RANLIB']
strip = ['$STRIP', '-x']
pkg-config = ['$PKG_CONFIG']
pkgconfig = ['$PKG_CONFIG']
python = ['$(command -v python3)']
[host_machine]
system = '$system'
EOF
    if [ "$system" = "darwin" ]; then
        echo "kernel = 'xnu'" >> "$cross"
        echo "subsystem = 'ios'" >> "$cross"
    fi
    cat >> "$cross" <<EOF
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
EOF
}

CROSS_IOS="$WORK_DEPS/cross-ios.meson"
CROSS_DARWIN="$WORK_DEPS/cross-darwin.meson"
gen_cross "$CROSS_IOS" ios
gen_cross "$CROSS_DARWIN" darwin

# 1. libffi
echo "[build] libffi-3.5.0"
( cd "$SRC/libffi-3.5.0" \
  && ./configure --host=aarch64-apple-darwin --prefix="$PREFIX" --enable-static --disable-shared \
  && make -j"$NCPU" \
  && make install ) > "$WORK_DEPS/libffi.log" 2>&1

# 2. glib (automatically fetches/builds subprojects proxy-libintl & pcre2 if needed)
echo "[build] glib-2.83.0"
rm -rf "$SRC/glib-2.83.0/_ios_build"
( cd "$SRC/glib-2.83.0" \
  && meson setup _ios_build --cross-file "$CROSS_IOS" --prefix="$PREFIX" \
        --buildtype=release --default-library=static \
        -Dtests=false -Dnls=disabled -Dintrospection=disabled \
        -Dselinux=disabled -Dlibmount=disabled -Ddtrace=disabled \
        -Dman-pages=disabled -Dglib_debug=disabled -Dxattr=false \
  && meson compile -C _ios_build -j "$NCPU" \
  && meson install -C _ios_build ) > "$WORK_DEPS/glib.log" 2>&1

# 3. libslirp
echo "[build] libslirp-v4.9.1"
rm -rf "$SRC/libslirp-v4.9.1/_ios_build"
( cd "$SRC/libslirp-v4.9.1" \
  && patch -p1 < "$ROOT/scripts/patches/libslirp-defer-tcp-read.patch" \
  && meson setup _ios_build --cross-file "$CROSS_DARWIN" --prefix="$PREFIX" \
        --buildtype=release --default-library=static \
  && meson compile -C _ios_build -j "$NCPU" \
  && meson install -C _ios_build ) > "$WORK_DEPS/libslirp.log" 2>&1

# 4. liblzma (decoder only)
echo "[build] liblzma 5.8.4"
( cd "$SRC/xz-5.8.4" \
  && ./configure --host=aarch64-apple-darwin --prefix="$PREFIX" --enable-static --disable-shared \
        --disable-xz --disable-xzdec --disable-lzmadec --disable-lzmainfo --disable-scripts \
        --disable-doc --disable-encoders --disable-nls \
  && make -j"$NCPU" \
  && make install ) > "$WORK_DEPS/liblzma.log" 2>&1

# Stage headers & static archives into ios/deps/
rm -rf "$OUT_DEPS/include/slirp" "$OUT_DEPS/include/lzma"
cp "$PREFIX/include/lzma.h" "$OUT_DEPS/include/"
cp -R "$PREFIX/include/lzma" "$OUT_DEPS/include/"
cp -R "$PREFIX/include/slirp" "$OUT_DEPS/include/slirp"
for lib in libslirp.a libglib-2.0.a libintl.a libpcre2-8.a libffi.a liblzma.a; do
    if [ -f "$PREFIX/lib/$lib" ]; then
        cp "$PREFIX/lib/$lib" "$OUT_DEPS/lib/$lib"
    fi
done

echo "=== iOS dependencies staged in $OUT_DEPS ==="
ls -lh "$OUT_DEPS/lib"
