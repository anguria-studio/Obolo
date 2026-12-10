#!/bin/sh
set -eu

XCODEGEN_VERSION="2.46.0"
XCODEGEN_SHA256="4d9e34b62172d645eed6457cac13fc222569974098ef4ee9c3368bedf0196806"
DEST="${1:?usage: scripts/install-xcodegen.sh <install-dir>}"

mkdir -p "$DEST"
tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/xcodegen-install-XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

curl -fsSL -o "$tmp_dir/xcodegen.zip" \
    "https://github.com/yonaskolb/XcodeGen/releases/download/${XCODEGEN_VERSION}/xcodegen.zip"
echo "${XCODEGEN_SHA256}  $tmp_dir/xcodegen.zip" | shasum -a 256 -c - >/dev/null
unzip -q "$tmp_dir/xcodegen.zip" -d "$tmp_dir"
cp -R "$tmp_dir/xcodegen/bin" "$DEST/"
cp -R "$tmp_dir/xcodegen/share" "$DEST/"
