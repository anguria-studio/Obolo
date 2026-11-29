#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
build_dir="$PWD/build/sync-validation-mac"
entitlements="$build_dir/Validation.entitlements"
mkdir -p "$build_dir"
cp Obolo.entitlements "$entitlements"
plutil -replace 'com\.apple\.developer\.icloud-container-environment' -string Development "$entitlements"

xcodegen generate
xcodebuild -project Obolo.xcodeproj -scheme Obolo -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$build_dir" \
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) OBOLO_SYNC_VALIDATION' \
    CODE_SIGN_ENTITLEMENTS="$entitlements" ONLY_ACTIVE_ARCH=NO build

app="$build_dir/Build/Products/Release/Obolo.app"
codesign --verify --deep --strict "$app"
signed_environment=$(codesign -d --entitlements - --xml "$app" | \
    plutil -extract 'com\.apple\.developer\.icloud-container-environment' raw -o - -)
test "$signed_environment" = Development
echo "Signed Mac validation app: $app"
