#!/usr/bin/env bash
set -euo pipefail

printf '%s\n' '=== macOS ==='
sw_vers || true
printf '\n%s\n' '=== Architecture ==='
uname -m
printf '\n%s\n' '=== Xcode ==='
xcodebuild -version 2>&1 || true
printf '\n%s\n' '=== macOS SDK ==='
xcrun --sdk macosx --show-sdk-version 2>&1 || true
printf '\n%s\n' '=== Swift ==='
swift --version 2>&1 || true
printf '\n%s\n' '=== Available SDKs ==='
xcodebuild -showsdks 2>&1 || true
printf '\n%s\n' '=== Rosetta (if applicable) ==='
if command -v sysctl >/dev/null 2>&1; then
  sysctl -n sysctl.proc_translated 2>/dev/null || echo 'Not running under Rosetta / value unavailable'
fi
