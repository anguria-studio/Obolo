#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CHECK_PROJECT=false
APP_PATH=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project)
      CHECK_PROJECT=true
      shift
      ;;
    --app)
      APP_PATH="${2:?missing path after --app}"
      shift 2
      ;;
    -h|--help)
      echo "Usage: Scripts/check-iphone-release.sh [--project] [--app path/to/Obolo.app]"
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

if [[ "$CHECK_PROJECT" == false && -z "$APP_PATH" ]]; then
  CHECK_PROJECT=true
fi

if [[ "$CHECK_PROJECT" == true ]]; then
  echo "==> Checking OboloiPhone Release and Debug build settings"
  xcodebuild -project OboloiPhone.xcodeproj -target OboloiPhone -configuration Release -showBuildSettings -json |
    jq -e 'first(.[] | select(.target == "OboloiPhone") | .buildSettings) |
      (.SWIFT_ACTIVE_COMPILATION_CONDITIONS | split(" ") | index("OBOLO_PHONE_DEV") == null)
      and (.CODE_SIGN_ENTITLEMENTS == "Configuration/Phone-Release.entitlements")
      and (.INFOPLIST_FILE == "Configuration/Phone-Release-Info.plist")
      and (.PRODUCT_BUNDLE_IDENTIFIER == "studio.anguria.obolo.iphone")' >/dev/null

  xcodebuild -project OboloiPhone.xcodeproj -target OboloiPhone -configuration Debug -showBuildSettings -json |
    jq -e 'first(.[] | select(.target == "OboloiPhone") | .buildSettings) |
      (.SWIFT_ACTIVE_COMPILATION_CONDITIONS | split(" ") | index("OBOLO_PHONE_DEV") != null)
      and (.CODE_SIGN_ENTITLEMENTS == "Configuration/Phone.entitlements")
      and (.INFOPLIST_FILE == "Configuration/Phone-Debug-Info.plist")
      and (.PRODUCT_BUNDLE_IDENTIFIER == "studio.anguria.obolo.iphone")' >/dev/null

  echo "==> Checking source plists and PrivacyInfo.xcprivacy"
  plutil -lint Apps/iPhone/Resources/PrivacyInfo.xcprivacy
  plutil -lint Configuration/Phone-Debug-Info.plist
  plutil -lint Configuration/Phone-Release-Info.plist

  python3 - Configuration/Phone-Debug-Info.plist Configuration/Phone-Release-Info.plist <<'PY'
import plistlib, sys

debug_path, release_path = sys.argv[1], sys.argv[2]
with open(debug_path, "rb") as f:
    debug_plist = plistlib.load(f)
with open(release_path, "rb") as f:
    release_plist = plistlib.load(f)

debug_modes = debug_plist.get("UIBackgroundModes")
release_modes = release_plist.get("UIBackgroundModes")
assert debug_modes == ["fetch", "processing", "remote-notification"], (
    f"Unexpected Debug UIBackgroundModes: {debug_modes!r}"
)
assert release_modes == ["fetch", "processing", "remote-notification"], (
    f"Unexpected Release UIBackgroundModes: {release_modes!r}"
)
for path, environment in (("Configuration/Phone.entitlements", "Development"),
                          ("Configuration/Phone-Release.entitlements", "Production")):
    with open(path, "rb") as f:
        entitlements = plistlib.load(f)
    assert entitlements["aps-environment"] == environment.lower(), path
    assert entitlements["com.apple.developer.icloud-container-environment"] == environment, path
    assert entitlements["com.apple.developer.icloud-container-identifiers"] == ["iCloud.studio.anguria.obolo"], path
    assert entitlements["com.apple.developer.icloud-services"] == ["CloudKit"], path
assert release_plist.get("ITSAppUsesNonExemptEncryption") is False, (
    f"Expected ITSAppUsesNonExemptEncryption = false, got {release_plist.get('ITSAppUsesNonExemptEncryption')!r}"
)

debug_without_modes = {k: v for k, v in debug_plist.items() if k != "UIBackgroundModes"}
release_without_modes = {k: v for k, v in release_plist.items() if k != "UIBackgroundModes"}
assert debug_without_modes == release_without_modes, (
    "Debug and Release Info.plist files diverged outside UIBackgroundModes"
)
PY
fi

if [[ -n "$APP_PATH" ]]; then
  echo "==> Checking built Release app bundle at $APP_PATH"
  plutil -lint "$APP_PATH/PrivacyInfo.xcprivacy"
  plutil -lint "$APP_PATH/Info.plist"

  if [[ -e "$APP_PATH/swift-nio-ssl_NIOSSL.bundle" ]]; then
    echo "Unexpected swift-nio-ssl_NIOSSL.bundle in Release app (breaks ITSAppUsesNonExemptEncryption = false)" >&2
    exit 1
  fi
  if [[ ! -f "$APP_PATH/Obolo" ]]; then
    echo "Missing Release binary at $APP_PATH/Obolo" >&2
    exit 1
  fi
  python3 - "$APP_PATH/Obolo" <<'PY'
import re, subprocess, sys

binary = sys.argv[1]
for cmd, pattern, label in (
    (["nm", binary], re.compile(rb"CNIOBoringSSL|NIOSSL", re.IGNORECASE), "BoringSSL / NIOSSL symbols"),
    (["strings", binary], re.compile(rb"CNIOBoringSSL|BoringSSL", re.IGNORECASE), "BoringSSL strings"),
):
    result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if result.returncode != 0:
        err = result.stderr.decode("utf-8", errors="replace").strip()
        sys.exit(f"{cmd[0]} failed on {binary}: {err or result.returncode}")
    if pattern.search(result.stdout):
        sys.exit(f"Unexpected {label} in Release Obolo binary")
PY

  python3 - "$APP_PATH/Info.plist" <<'PY'
import plistlib, sys

with open(sys.argv[1], "rb") as f:
    info = plistlib.load(f)

assert info.get("CFBundleIdentifier") == "studio.anguria.obolo.iphone", (
    f"Unexpected CFBundleIdentifier: {info.get('CFBundleIdentifier')!r}"
)
assert info.get("ITSAppUsesNonExemptEncryption") is False, (
    f"Expected Release app ITSAppUsesNonExemptEncryption = false, got {info.get('ITSAppUsesNonExemptEncryption')!r}"
)

modes = info.get("UIBackgroundModes")
assert modes == ["fetch", "processing", "remote-notification"], (
    f"Unexpected Release app UIBackgroundModes: {modes!r}"
)

tasks = info.get("BGTaskSchedulerPermittedIdentifiers") or []
for required in (
    "studio.anguria.obolo.iphone.reminders",
    "studio.anguria.obolo.iphone.import-scan.*",
):
    assert required in tasks, f"Missing BGTaskSchedulerPermittedIdentifiers entry: {required}"

icon_name = (
    (info.get("CFBundleIcons") or {})
    .get("CFBundlePrimaryIcon", {})
    .get("CFBundleIconName")
)
assert icon_name == "AppIcon", f"Unexpected primary AppIcon name: {icon_name!r}"
PY
fi
