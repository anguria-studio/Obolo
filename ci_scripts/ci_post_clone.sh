#!/bin/sh
set -eu

cd "$CI_PRIMARY_REPOSITORY_PATH"

xcodegen_dir="$(mktemp -d "${TMPDIR:-/tmp}/xcodegen-XXXXXX")"
trap 'rm -rf "$xcodegen_dir"' EXIT
./scripts/install-xcodegen.sh "$xcodegen_dir"
"$xcodegen_dir/bin/xcodegen" generate --spec project-iphone.yml
