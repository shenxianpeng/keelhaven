#!/bin/bash
# Writes the signed Sparkle feed for one release (issue #111): appcast.xml,
# with a single item pointing at the DMG on keelhaven.app/downloads. Both
# release paths attach it to the GitHub Release, and the site deploys mirror
# it to https://keelhaven.app/appcast.xml next to the DMG.
#
# Signs twice with the same EdDSA key: the DMG (sparkle:edSignature) and
# then the feed itself, since the app sets SURequireSignedFeed. The private
# key comes from $SPARKLE_ED_PRIVATE_KEY when set (CI), otherwise from the
# login keychain, where Sparkle's generate_keys put it (docs/RELEASING.md).
#
# Usage: make-appcast.sh <Keelhaven.app> <Keelhaven-x.y.z.dmg> <out.xml> [download base URL]
set -euo pipefail

APP="$1"
DMG="$2"
OUT="$3"
BASE_URL="${4:-https://keelhaven.app/downloads}"

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Shipped inside the Sparkle package xcodebuild resolved for the build.
SIGN_UPDATE="$REPO_ROOT/build/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
[[ -x "$SIGN_UPDATE" ]] || { echo "No sign_update at $SIGN_UPDATE: build the app first." >&2; exit 1; }

sign() {
    if [[ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]]; then
        # stdin, never argv: argv is visible to every process on the machine.
        printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | "$SIGN_UPDATE" --ed-key-file - "$@"
    else
        "$SIGN_UPDATE" "$@"
    fi
}

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
VERSION=$(plist CFBundleShortVersionString)
BUILD=$(plist CFBundleVersion)
MIN_SYSTEM=$(plist LSMinimumSystemVersion)

# Prints: sparkle:edSignature="…" length="…"
ENCLOSURE_SIGNATURE=$(sign "$DMG")

cat > "$OUT" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Keelhaven</title>
    <item>
      <title>Keelhaven $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_SYSTEM</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>https://github.com/shenxianpeng/keelhaven/releases/tag/v$VERSION</sparkle:fullReleaseNotesLink>
      <enclosure url="$BASE_URL/$(basename "$DMG")" $ENCLOSURE_SIGNATURE type="application/octet-stream"/>
    </item>
  </channel>
</rss>
EOF

# Embeds the feed's own signature in the file.
sign "$OUT"
echo "Wrote $OUT (Keelhaven $VERSION, build $BUILD)"
