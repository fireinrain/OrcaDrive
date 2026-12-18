#!/usr/bin/env bash
# Usage: ./scripts/inspect-framework-architectures.sh /path/to/TDLibFramework.framework
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: $0 /path/to/Framework.framework" >&2
  exit 2
fi

framework="$1"
binary_name="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$framework/Info.plist" 2>/dev/null || true)"
if [[ -z "$binary_name" ]]; then
  echo "Cannot read CFBundleExecutable from $framework/Info.plist" >&2
  exit 1
fi
binary="$framework/$binary_name"
if [[ ! -f "$binary" ]]; then
  echo "Framework binary not found: $binary" >&2
  exit 1
fi

file "$binary"
lipo -info "$binary"

architectures="$(lipo -archs "$binary")"
for required in x86_64 arm64; do
  if ! grep -qw "$required" <<<"$architectures"; then
    echo "MISSING REQUIRED ARCHITECTURE: $required" >&2
    exit 1
  fi
done

echo 'Universal Intel + Apple Silicon slices found.'
