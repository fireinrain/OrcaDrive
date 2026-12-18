#!/usr/bin/env bash
# Scans the working tree for secrets that must never be committed.
# Usage: ./scripts/check-secrets.sh [root]
set -euo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# Known fake placeholders used in tests/documentation.
PLACEHOLDERS='0123456789abcdef0123456789abcdef|hashed-value|secret-value'

EXCLUDES=(
    --exclude-dir=.build
    --exclude-dir=.git
    --exclude-dir=DerivedData
    --exclude-dir=Tele2Drive-main
    --exclude=Package.resolved
    --exclude=check-secrets.sh
    --exclude=*.xcuserstate
)

fail=0

scan() {
    local pattern="$1"
    local description="$2"
    local matches
    matches="$(
        grep -rInE "$pattern" "$ROOT" "${EXCLUDES[@]}" 2>/dev/null \
            | grep -vE "$PLACEHOLDERS" || true
    )"
    if [ -n "$matches" ]; then
        echo "POSSIBLE SECRET ($description):" >&2
        echo "$matches" >&2
        fail=1
    fi
}

# 32-hex api_hash assigned literally.
scan 'api_?[Hh]ash[[:space:]]*[:=][[:space:]]*"[0-9a-fA-F]{32}"' 'api_hash literal'
# Phone number literals near an assignment.
scan 'phone_?number[[:space:]]*[:=][[:space:]]*"\+?[0-9]{8,}' 'phone number literal'
# TDLib database encryption key literals.
scan 'database_encryption_key[[:space:]]*[:=][[:space:]]*"[A-Za-z0-9+/=]{16,}"' 'tdlib database key'
# Private keys.
scan 'BEGIN (RSA|OPENSSH|EC|DSA) PRIVATE KEY' 'private key'
# TDLib session/database artifacts.
scan '(td\.binlog|key_datas|\.session$)' 'telegram session artifact'

if [ "$fail" -ne 0 ]; then
    echo 'Secret scan failed.' >&2
    exit 1
fi

echo 'Secret scan clean.'
