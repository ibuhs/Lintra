#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
set -euo pipefail
cd "$(dirname "$0")/.."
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
xcodebuild -project ubuntuiOS.xcodeproj -scheme ubuntuiOS -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath build/Xcode \
    COMPILER_INDEX_STORE_ENABLE=NO "${args[@]}" build

app="$PWD/build/Xcode/Build/Products/Release-iphoneos/ubuntuiOS.app"
if [[ -n "${UBUNTUIOS_TEAM:-}" ]]; then
    codesign --verify --deep --strict "$app"
    package="$(mktemp -d "$PWD/build/package.XXXXXX")"
    trap 'rm -rf "$package"' EXIT
    mkdir "$package/Payload"
    ditto "$app" "$package/Payload/ubuntuiOS.app"
    ditto -c -k --keepParent "$package/Payload" "$PWD/build/ubuntuiOS.ipa"
    echo "$PWD/build/ubuntuiOS.ipa"
else
    echo "$app"
fi
