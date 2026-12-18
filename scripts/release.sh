#!/usr/bin/env bash
# Developer ID release pipeline (docs/15 §5).
#
# Usage:
#   ./scripts/release.sh check   # verify tools and environment variables only
#   ./scripts/release.sh build   # archive -> export -> verify -> notarize -> staple
#
# Required environment:
#   DEVELOPER_ID_APP  signing identity, e.g. "Developer ID Application: Name (TEAMID)"
#   TEAM_ID           Apple Developer team identifier
#   NOTARY_PROFILE    notarytool keychain profile name
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MODE="${1:-check}"
REQUIRED_ENV=(DEVELOPER_ID_APP TEAM_ID NOTARY_PROFILE)

check_tools() {
    for tool in xcodebuild codesign xcrun spctl ditto; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            echo "missing tool: $tool" >&2
            exit 2
        fi
    done
}

check_env() {
    local missing=()
    for name in "${REQUIRED_ENV[@]}"; do
        if [ -z "${!name:-}" ]; then
            missing+=("$name")
        fi
    done
    if [ ${#missing[@]} -gt 0 ]; then
        echo "Missing environment variables: ${missing[*]}" >&2
        echo "See docs/15-构建签名与发布.md" >&2
        exit 2
    fi
}

case "$MODE" in
check)
    check_tools
    check_env
    echo 'release prerequisites present'
    ;;
build)
    check_tools
    check_env

    ARCHIVE="build/OrcaDrive.xcarchive"
    EXPORT="build/export"
    rm -rf "$ARCHIVE" "$EXPORT"
    mkdir -p build

    xcodebuild -project OrcaDrive.xcodeproj -scheme OrcaDrive \
        -configuration Release -archivePath "$ARCHIVE" archive

    xcodebuild -exportArchive -archivePath "$ARCHIVE" \
        -exportOptionsPlist scripts/ExportOptions.plist -exportPath "$EXPORT"

    APP="$EXPORT/OrcaDrive.app"
    codesign --verify --deep --strict "$APP"

    ditto -c -k --keepParent "$APP" "$EXPORT/OrcaDrive.zip"
    xcrun notarytool submit "$EXPORT/OrcaDrive.zip" \
        --keychain-profile "$NOTARY_PROFILE" --wait

    xcrun stapler staple "$APP"
    spctl --assess --type execute --verbose "$APP"
    echo "Release ready at $EXPORT"
    ;;
*)
    echo "Usage: $0 [check|build]" >&2
    exit 2
    ;;
esac
