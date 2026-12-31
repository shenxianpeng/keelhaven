#!/bin/bash
# Notarizes one Developer-ID-signed Keelhaven.app or .dmg with Apple, staples
# the ticket to it, and checks the staple. Shared by both release paths
# (.github/workflows/release.yml and Scripts/release-local.sh) so they can't
# drift apart. See docs/RELEASING.md § Developer ID + notarization.
#
# Credentials, first match wins — never as arguments of this script, which
# any process on the machine could read:
#   - App Store Connect API key (CI): AC_API_KEY_ID, AC_API_ISSUER_ID and
#     AC_API_KEY_P8_BASE64 in the environment.
#   - A notarytool keychain profile (a release Mac): NOTARY_PROFILE, default
#     "keelhaven-notary", saved once with `xcrun notarytool store-credentials`.
#
# Usage: notarize.sh <Keelhaven.app | Keelhaven-x.y.z.dmg>
set -euo pipefail

TARGET="${1:?Usage: notarize.sh <Keelhaven.app | file.dmg>}"
[[ -e "$TARGET" ]] || { echo "No such file: $TARGET" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

if [[ -n "${AC_API_KEY_P8_BASE64:-}" ]]; then
    : "${AC_API_KEY_ID:?AC_API_KEY_ID is not set}"
    : "${AC_API_ISSUER_ID:?AC_API_ISSUER_ID is not set}"
    printf '%s' "$AC_API_KEY_P8_BASE64" | base64 --decode -o "$WORK/AuthKey.p8"
    AUTH=(--key "$WORK/AuthKey.p8" --key-id "$AC_API_KEY_ID" --issuer "$AC_API_ISSUER_ID")
else
    AUTH=(--keychain-profile "${NOTARY_PROFILE:-keelhaven-notary}")
fi

# Apple takes a zip, dmg or pkg, never a bare bundle; the ticket is stapled
# to the bundle itself afterwards.
if [[ -d "$TARGET" ]]; then
    UPLOAD="$WORK/$(basename "$TARGET").zip"
    ditto -c -k --keepParent "$TARGET" "$UPLOAD"
else
    UPLOAD="$TARGET"
fi

echo "Submitting $(basename "$TARGET") for notarization..."
# --wait returns once Apple has decided, and exits 0 for a rejection too,
# so the verdict is read from the result rather than the exit status.
RESULT=$(xcrun notarytool submit "$UPLOAD" "${AUTH[@]}" --wait --output-format json)
STATUS=$(plutil -extract status raw -o - - <<<"$RESULT")
ID=$(plutil -extract id raw -o - - <<<"$RESULT")
echo "Submission $ID: $STATUS"

if [[ "$STATUS" != "Accepted" ]]; then
    # Apple's log names each binary it refused and why — usually a nested
    # executable without the hardened runtime or a secure timestamp.
    xcrun notarytool log "$ID" "${AUTH[@]}" >&2 || true
    exit 1
fi

xcrun stapler staple "$TARGET"
xcrun stapler validate "$TARGET"
