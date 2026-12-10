#!/usr/bin/env bash
set -euo pipefail

# Fast local verification matching GitHub Actions checks, without waiting on hosted macOS queues.
# Usage:
#   ./scripts/verify.sh           # run all suites sequentially
#   ./scripts/verify.sh iphone    # iPhone unit tests + Release build + CI invariants
#   ./scripts/verify.sh mac       # Mac unit tests
#   ./scripts/verify.sh core      # OboloCore Swift package tests
#   ./scripts/verify.sh import    # Obolo Mail Preview tests

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

run_core() {
  echo "==> Testing OboloCore"
  swift test --package-path Core
}

run_iphone() {
  echo "==> Generating OboloiPhone.xcodeproj"
  xcodegen generate --spec project-iphone.yml

  echo "==> Running OboloiPhoneTests"
  xcodebuild -project OboloiPhone.xcodeproj -scheme OboloiPhoneTests \
    -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test

  echo "==> Building OboloiPhone (Release, generic/platform=iOS)"
  local derived="${TMPDIR:-/tmp}/obolo-verify-phone"
  xcodebuild -project OboloiPhone.xcodeproj -scheme OboloiPhone -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO build

  echo "==> Checking OboloiPhone Release invariants"
  xcodebuild -project OboloiPhone.xcodeproj -scheme OboloiPhone -configuration Release \
    -destination 'generic/platform=iOS' -showBuildSettings -json |
    jq -e 'first(.[] | select(.target == "OboloiPhone") | .buildSettings) |
      (.SWIFT_ACTIVE_COMPILATION_CONDITIONS | split(" ") | index("OBOLO_PHONE_DEV") == null)
      and ((.CODE_SIGN_ENTITLEMENTS // "") == "")' >/dev/null
  plutil -lint "$derived/Build/Products/Release-iphoneos/Obolo.app/PrivacyInfo.xcprivacy"
  local info="$derived/Build/Products/Release-iphoneos/Obolo.app/Info.plist"
  test "$(plutil -extract ITSAppUsesNonExemptEncryption raw -o - "$info")" = false
  if plutil -convert json -o - "$info" | jq -e '(.UIBackgroundModes // []) | index("remote-notification") != null' >/dev/null; then
    echo "Unexpected remote-notification background mode in Release iPhone Info.plist" >&2
    exit 1
  fi
}

run_mac() {
  echo "==> Generating Obolo.xcodeproj"
  xcodegen generate

  echo "==> Running Obolo (Mac) tests"
  xcodebuild -project Obolo.xcodeproj -scheme Obolo \
    -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
}

run_import() {
  echo "==> Generating OboloMailPreview.xcodeproj"
  xcodegen generate --spec project-mail-preview.yml

  echo "==> Running Obolo Mail Preview tests"
  xcodebuild -project OboloMailPreview.xcodeproj -scheme "Obolo Mail Preview" \
    -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
}

targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
  targets=(core iphone mac import)
fi

for target in "${targets[@]}"; do
  case "$target" in
    core)   run_core ;;
    iphone) run_iphone ;;
    mac)    run_mac ;;
    import) run_import ;;
    all)    run_core; run_iphone; run_mac; run_import ;;
    *)
      echo "Unknown target: $target (expected: all, core, iphone, mac, import)" >&2
      exit 2
      ;;
  esac
done

echo "==> All requested checks passed."
