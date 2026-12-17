#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

# The zone: OboloValidation5b, or OboloValidation38 with --zone 38. The phone's test app has
# to be built for the same one (project-sync-validation.yml).
zone_flag=OBOLO_VALIDATION_5B
case "${1:-} ${2:-}" in
    " "|"--zone 5b") ;;
    "--zone 38") zone_flag= ;;
    *) echo "Usage: $0 [--zone 5b|38]" >&2; exit 2 ;;
esac
build_dir="$PWD/build/sync-validation-mac"
entitlements="$build_dir/Validation.entitlements"
mkdir -p "$build_dir"
cp Configuration/Mac.entitlements "$entitlements"
plutil -replace 'com\.apple\.developer\.icloud-container-environment' -string Development "$entitlements"

xcodegen generate
xcodebuild -project Obolo.xcodeproj -scheme Obolo -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$build_dir" \
    "SWIFT_ACTIVE_COMPILATION_CONDITIONS=\$(inherited) OBOLO_SYNC_VALIDATION $zone_flag" \
    CODE_SIGN_ENTITLEMENTS="$entitlements" ONLY_ACTIVE_ARCH=NO build

app="$build_dir/Build/Products/Release/Obolo.app"
codesign --verify --deep --strict "$app"
signed_environment=$(codesign -d --entitlements - --xml "$app" | \
    plutil -extract 'com\.apple\.developer\.icloud-container-environment' raw -o - -)
test "$signed_environment" = Development
zone=OboloValidation38
if [ -n "$zone_flag" ]; then zone=OboloValidation5b; fi
echo "Signed Mac validation app, zone $zone: $app"
