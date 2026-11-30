#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."
unsigned=false
case "${1:-}" in
    "") ;;
    --unsigned) unsigned=true ;;
    *) echo "Usage: $0 [--unsigned]" >&2; exit 2 ;;
esac
mode="${UBUNTUIOS_VPN_MODE:-embedded}"
case "$mode" in
    embedded)
        project=ubuntuiOSLocal; derived=build/XcodeLocal
        ipa=ubuntuiOS.ipa; release_suffix=unsigned
        ;;
    external)
        project=ubuntuiOS; derived=build/Xcode
        ipa=ubuntuiOSExternalVPN.ipa; release_suffix=external-vpn-unsigned
        ;;
    sidestore)
        project=ubuntuiOS; derived=build/Xcode
        unsigned=true; release_suffix=SideStore
        ;;
    *) echo "Set UBUNTUIOS_VPN_MODE to embedded, external, or sidestore." >&2; exit 2 ;;
esac
scripts/prepare.sh
args=()
signed=false
if [[ "$unsigned" == false && -n "${UBUNTUIOS_TEAM:-}" ]]; then
    signed=true
    args+=("DEVELOPMENT_TEAM=$UBUNTUIOS_TEAM" -allowProvisioningUpdates)
else
    args+=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM=)
fi
if [[ -n "${UBUNTUIOS_BUNDLE_ID:-}" ]]; then
    args+=("UBUNTUIOS_BUNDLE_ID=$UBUNTUIOS_BUNDLE_ID")
elif [[ "$unsigned" == true ]]; then
    args+=(UBUNTUIOS_BUNDLE_ID=com.kc.ibuhs.ubuntuios)
fi
xcodebuild -project "$project.xcodeproj" -scheme ubuntuiOS -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$derived" \
    COMPILER_INDEX_STORE_ENABLE=NO "${args[@]}" build

app="$PWD/$derived/Build/Products/Release-iphoneos/ubuntuiOS.app"
if [[ "$signed" == false && "$unsigned" == false ]]; then
    echo "$app"
    exit 0
fi

package="$(mktemp -d "$PWD/build/package.XXXXXX")"
trap 'rm -rf "$package"' EXIT
mkdir "$package/Payload"
packaged_app="$package/Payload/ubuntuiOS.app"
ditto "$app" "$packaged_app"

if [[ "$signed" == true ]]; then
    codesign --verify --deep --strict "$app"
    output="$PWD/build/$ipa"
else
    if [[ "$mode" == sidestore ]]; then
        # SideStore may skip ExtensionKit bundles when rewriting bundle identifiers.
        rm -rf "$packaged_app/Extensions" "$packaged_app/Frameworks/StikJIT.framework"
        if [[ -n "$(find "$packaged_app" -name '*.appex' -print -quit)" ]]; then
            echo "The SideStore IPA must contain no app extensions." >&2
            exit 1
        fi
        if xcrun otool -L "$packaged_app/ubuntuiOS" | grep -F 'StikJIT.framework' >/dev/null; then
            echo "The SideStore executable must run without the bundled StikJIT framework." >&2
            exit 1
        fi
    fi
    # Bundled frameworks can carry signatures even when Xcode signs no targets.
    while IFS= read -r -d '' binary; do
        if codesign -d "$binary" >/dev/null 2>&1; then
            codesign --remove-signature "$binary"
        fi
    done < <(find "$packaged_app" -type f -perm -100 -print0)
    find "$packaged_app" -name embedded.mobileprovision -type f -delete
    find "$packaged_app" -type d -name _CodeSignature -prune -exec rm -rf {} +
    version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$packaged_app/Info.plist")"
    output="$PWD/build/releases/Lintra-v$version-$release_suffix.ipa"
    mkdir -p "$PWD/build/releases"
fi

ditto -c -k --norsrc --keepParent "$package/Payload" "$package/Lintra.ipa"
mv "$package/Lintra.ipa" "$output"
echo "$output"
