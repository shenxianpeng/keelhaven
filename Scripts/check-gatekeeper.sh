#!/bin/bash
# Asks Gatekeeper what a downloader's Mac will ask of a release DMG, and
# fails unless every answer is "accepted, notarized Developer ID": the disk
# image when it is opened, and the app inside it when it is first launched.
# Run by both release paths after notarization (docs/RELEASING.md).
#
# Usage: check-gatekeeper.sh <Keelhaven-x.y.z.dmg>
set -euo pipefail

DMG="${1:?Usage: check-gatekeeper.sh <file.dmg>}"

echo "Gatekeeper, opening the DMG:"
spctl --assess --type open --context context:primary-signature -vv "$DMG"
xcrun stapler validate "$DMG"

MOUNT=$(mktemp -d)
trap 'hdiutil detach -quiet "$MOUNT" || true; rmdir "$MOUNT" 2>/dev/null || true' EXIT
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$MOUNT" "$DMG"
APP="$MOUNT/Keelhaven.app"

echo "Gatekeeper, launching the app:"
codesign --verify --deep --strict --verbose=2 "$APP"
# spctl prints "source=Notarized Developer ID" for a notarized app; a signed
# but unnotarized one reads "source=Developer ID" and is still rejected.
VERDICT=$(spctl --assess --type execute -vv "$APP" 2>&1) || { echo "$VERDICT" >&2; exit 1; }
echo "$VERDICT"
[[ "$VERDICT" == *"source=Notarized Developer ID"* ]] || { echo "Accepted, but not as notarized" >&2; exit 1; }
xcrun stapler validate "$APP"

# Notarization refuses a debuggable app, and an ad-hoc-only entitlement
# has no business in a signed one.
ENTITLEMENTS=$(codesign -d --entitlements - --xml "$APP" 2>/dev/null || true)
for key in com.apple.security.get-task-allow com.apple.security.cs.disable-library-validation; do
    if [[ "$ENTITLEMENTS" == *"$key"* ]]; then
        echo "The app still carries $key" >&2
        exit 1
    fi
done

# Every executable inside — restic, Sparkle's helpers — must carry the same
# team as the app, or the hardened runtime refuses to load or launch it.
TEAM=$(codesign -dv "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')
[[ -n "$TEAM" && "$TEAM" != "not set" ]] || { echo "The app has no team: not Developer ID signed" >&2; exit 1; }
while IFS= read -r -d '' f; do
    if file -b "$f" | grep -q "Mach-O"; then
        t=$(codesign -dv "$f" 2>&1 | sed -n 's/^TeamIdentifier=//p')
        if [[ "$t" != "$TEAM" ]]; then
            echo "Signed by team '$t', not $TEAM: ${f#"$MOUNT"/}" >&2
            exit 1
        fi
    fi
done < <(find "$APP" -type f -perm -u+x -print0)
echo "Gatekeeper accepts $(basename "$DMG"), team $TEAM."
