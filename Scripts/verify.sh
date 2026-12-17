#!/usr/bin/env bash
set -euo pipefail

# Fast local verification matching GitHub Actions checks, without waiting on hosted macOS queues.
# Usage:
#   ./Scripts/verify.sh           # run all suites sequentially
#   ./Scripts/verify.sh iphone    # iPhone unit tests + Release build + CI invariants
#   ./Scripts/verify.sh mac       # Mac unit tests
#   ./Scripts/verify.sh core      # OboloCore Swift package tests
#   ./Scripts/verify.sh import    # Obolo Import tests

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

run_core() {
  echo "==> Testing OboloCore"
  swift test --package-path Packages/Core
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
  "$ROOT/Scripts/check-iphone-release.sh" --project --app "$derived/Build/Products/Release-iphoneos/Obolo.app"
  rm -rf "$derived"
}

run_mac() {
  echo "==> Generating Obolo.xcodeproj"
  xcodegen generate

  echo "==> Running Obolo (Mac) tests"
  xcodebuild -project Obolo.xcodeproj -scheme Obolo \
    -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO test
}

run_import() {
  echo "==> Generating Obolo.xcodeproj"
  xcodegen generate

  echo "==> Running Obolo Import Tests"
  xcodebuild -project Obolo.xcodeproj -scheme "Obolo Import Tests" \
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
