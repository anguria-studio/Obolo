#!/bin/sh
set -eu

if [ "${CI_XCODEBUILD_EXIT_CODE:-1}" != "0" ]; then
    exit 0
fi

case "${CI_XCODEBUILD_ACTION:-}" in
    archive)
        cd "$CI_PRIMARY_REPOSITORY_PATH"
        if [ -n "${CI_ARCHIVE_PATH:-}" ]; then
            ./scripts/check-iphone-release.sh --project --app "$CI_ARCHIVE_PATH/Products/Applications/Obolo.app"
        else
            ./scripts/check-iphone-release.sh --project
        fi
        ;;
    build)
        if [ "${CI_XCODE_SCHEME:-}" = "OboloiPhone" ]; then
            cd "$CI_PRIMARY_REPOSITORY_PATH"
            ./scripts/check-iphone-release.sh --project
            release_derived="$(mktemp -d "${TMPDIR:-/tmp}/obolo-iphone-release-XXXXXX")"
            trap 'rm -rf "$release_derived"' EXIT
            if [ -n "${CI_DERIVED_DATA_PATH:-}" ] && [ -d "$CI_DERIVED_DATA_PATH/SourcePackages" ]; then
                xcodebuild -project OboloiPhone.xcodeproj -scheme OboloiPhone -configuration Release \
                    -destination 'generic/platform=iOS' \
                    -derivedDataPath "$release_derived" \
                    -clonedSourcePackagesDirPath "$CI_DERIVED_DATA_PATH/SourcePackages" \
                    CODE_SIGNING_ALLOWED=NO build
            else
                xcodebuild -project OboloiPhone.xcodeproj -scheme OboloiPhone -configuration Release \
                    -destination 'generic/platform=iOS' \
                    -derivedDataPath "$release_derived" \
                    CODE_SIGNING_ALLOWED=NO build
            fi
            ./scripts/check-iphone-release.sh --app "$release_derived/Build/Products/Release-iphoneos/Obolo.app"
        fi
        ;;
esac
