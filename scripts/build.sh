#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."
case "${UBUNTUIOS_VPN_MODE:-embedded}" in
    embedded) project=ubuntuiOSLocal; derived=build/XcodeLocal; ipa=ubuntuiOS.ipa ;;
    external) project=ubuntuiOS; derived=build/Xcode; ipa=ubuntuiOSExternalVPN.ipa ;;
    *) echo "Set UBUNTUIOS_VPN_MODE to embedded or external." >&2; exit 2 ;;
esac
scripts/prepare.sh
args=()
if [[ -n "${UBUNTUIOS_TEAM:-}" ]]; then
    args+=("DEVELOPMENT_TEAM=$UBUNTUIOS_TEAM" -allowProvisioningUpdates)
else
    args+=(CODE_SIGNING_ALLOWED=NO)
fi
if [[ -n "${UBUNTUIOS_BUNDLE_ID:-}" ]]; then
    args+=("UBUNTUIOS_BUNDLE_ID=$UBUNTUIOS_BUNDLE_ID")
fi
xcodebuild -project "$project.xcodeproj" -scheme ubuntuiOS -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$derived" \
    COMPILER_INDEX_STORE_ENABLE=NO "${args[@]}" build

app="$PWD/$derived/Build/Products/Release-iphoneos/ubuntuiOS.app"
if [[ -n "${UBUNTUIOS_TEAM:-}" ]]; then
    codesign --verify --deep --strict "$app"
    package="$(mktemp -d "$PWD/build/package.XXXXXX")"
    trap 'rm -rf "$package"' EXIT
    mkdir "$package/Payload"
    ditto "$app" "$package/Payload/ubuntuiOS.app"
    ditto -c -k --keepParent "$package/Payload" "$PWD/build/$ipa"
    echo "$PWD/build/$ipa"
else
    echo "$app"
fi
