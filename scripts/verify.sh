#!/usr/bin/env bash
# Repository quality gate. Run from anywhere: ./scripts/verify.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

echo '== swift format =='
swift format lint --strict --recursive .

echo '== Domain tests =='
(cd Packages/Domain && swift test)

echo '== OrcaDriveCore tests =='
(cd Packages/OrcaDriveCore && swift test)

echo '== app build =='
xcodebuild -project OrcaDrive.xcodeproj -scheme OrcaDrive -destination 'platform=macOS' build -quiet

echo '== secret scan =='
"$ROOT/scripts/check-secrets.sh"

echo '== dependency pins =='
# Packages/Domain has no external dependencies, so it has no Package.resolved.
for resolved in \
    Packages/OrcaDriveCore/Package.resolved \
    OrcaDrive.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved; do
    if [ -f "$resolved" ]; then
        echo "present: $resolved"
    else
        echo "missing: $resolved (run swift package resolve)" >&2
        exit 1
    fi
done

echo 'All checks passed.'
