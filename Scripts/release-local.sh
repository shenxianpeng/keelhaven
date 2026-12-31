#!/bin/bash
# Manual twin of .github/workflows/release.yml — cuts a public release
# entirely from this Mac, for when Actions minutes are exhausted (the same
# situation Scripts/deploy-site.sh exists for). Produces what the workflow's
# no-secrets path would: an ad-hoc-signed universal Keelhaven-<version>.dmg
# attached to a GitHub Release with the version's notes
# (Scripts/release-notes.sh) and the first-launch note, then mirrored to
# https://keelhaven.app/downloads/ with latest.json — which is what flips
# the site's download button on — and appcast.xml, the signed feed in-app
# updates read (signed with the EdDSA key in this Mac's login keychain; see
# docs/RELEASING.md § In-app updates).
#
# Unlike the workflow, this also runs the core tests first: with no Actions
# quota the PR gate never ran, so this is the only gate left.
#
# Developer ID: when this Mac's keychain holds a "Developer ID Application"
# identity, the release is signed with it, notarized through the notarytool
# keychain profile $NOTARY_PROFILE (default keelhaven-notary), stapled and
# checked against Gatekeeper, like the workflow with its secrets set; the
# first-launch note is then left out. KEELHAVEN_ADHOC=1 forces the ad-hoc
# path. Setup: docs/RELEASING.md § Developer ID + notarization.
#
# Usage: release-local.sh <version>        e.g. release-local.sh 0.2.0
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-}"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Usage: release-local.sh <version>   e.g. release-local.sh 0.2.0" >&2
    exit 1
fi
TAG="v$VERSION"

command -v gh >/dev/null || { echo "Needs the GitHub CLI: brew install gh" >&2; exit 1; }
command -v xcodegen >/dev/null || { echo "Needs XcodeGen: brew install xcodegen" >&2; exit 1; }

# A release must be rebuildable from its tag — refuse uncommitted work.
if ! git diff-index --quiet HEAD --; then
    echo "Working tree has uncommitted changes — commit or stash first." >&2
    exit 1
fi
if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
    echo "Tag $TAG already exists." >&2
    exit 1
fi
branch=$(git branch --show-current)
if [[ "$branch" != "main" ]]; then
    echo "⚠️  Releasing '$branch', not main."
fi

NOTARY_PROFILE="${NOTARY_PROFILE:-keelhaven-notary}"
export NOTARY_PROFILE
SIGN_ID=""
if [[ "${KEELHAVEN_ADHOC:-}" != "1" ]]; then
    SIGN_ID=$(security find-identity -v -p codesigning \
        | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -n 1)
fi
if [[ -n "$SIGN_ID" ]]; then
    # e.g. "Developer ID Application: Xianpeng Shen (AB12CD34EF)"
    TEAM_ID=$(sed -n 's/.*(\([A-Z0-9]\{10\}\))$/\1/p' <<<"$SIGN_ID")
    # Signing without notarizing would still show "Apple could not
    # verify…", so a missing profile stops here, before anything is built.
    if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
        echo "Found \"$SIGN_ID\" but no notarytool profile \"$NOTARY_PROFILE\"." >&2
        echo "Save one (docs/RELEASING.md), or run with KEELHAVEN_ADHOC=1." >&2
        exit 1
    fi
    echo "Signing with $SIGN_ID; notarizing with profile $NOTARY_PROFILE."
else
    echo "No Developer ID identity: this release is ad-hoc signed, not notarized."
fi

# Before the tests and the build: a release without its notes stops here.
# The check for uncommitted work above does not see a new, untracked file.
NOTES_SOURCE="docs/release-notes/$TAG.md"
if [[ -f "$NOTES_SOURCE" ]] && ! git ls-files --error-unmatch "$NOTES_SOURCE" >/dev/null 2>&1; then
    echo "$NOTES_SOURCE is not committed yet." >&2
    exit 1
fi
NOTES=$(mktemp)
trap 'rm -f "$NOTES"' EXIT
if [[ -n "$SIGN_ID" ]]; then
    # Notarized: nothing for anyone to allow, so no walkthrough.
    ./Scripts/release-notes.sh "$VERSION" --notarized > "$NOTES"
else
    ./Scripts/release-notes.sh "$VERSION" > "$NOTES"
fi

echo "Running core tests..."
swift test --package-path KeelhavenCore

echo "Building Keelhaven $VERSION (universal)..."
./Scripts/fetch-restic.sh universal
xcodegen generate
# Same build settings as the workflow: identity "-" is ad-hoc (arm64 refuses
# entirely unsigned binaries), and a Developer ID build drops the ad-hoc-only
# disable-library-validation entitlement and Xcode's injected get-task-allow,
# which notarization refuses. The build number is the
# commit count, as in the workflow: in-app updates compare build numbers.
# netrc: resolving Sparkle's binary otherwise asks the keychain for GitHub
# credentials it does not need, and waits on that dialog.
if [[ -n "$SIGN_ID" ]]; then
    SIGN_SETTINGS=(CODE_SIGN_IDENTITY="$SIGN_ID" DEVELOPMENT_TEAM="$TEAM_ID"
        OTHER_CODE_SIGN_FLAGS=--timestamp CODE_SIGN_ENTITLEMENTS=
        CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)
else
    SIGN_SETTINGS=(CODE_SIGN_IDENTITY=-)
fi
xcodebuild \
    -project Keelhaven.xcodeproj \
    -scheme Keelhaven \
    -configuration Release \
    -derivedDataPath build \
    -quiet \
    -packageAuthorizationProvider netrc \
    build \
    CODE_SIGN_STYLE=Manual \
    "${SIGN_SETTINGS[@]}" \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO

APP=build/Build/Products/Release/Keelhaven.app
DMG="Keelhaven-$VERSION.dmg"
if [[ -n "$SIGN_ID" ]]; then
    ./Scripts/notarize.sh "$APP"
    DMG_SIGN_IDENTITY="$SIGN_ID" ./Scripts/make-dmg.sh "$APP" "$DMG"
    ./Scripts/notarize.sh "$DMG"
    ./Scripts/check-gatekeeper.sh "$DMG"
else
    ./Scripts/make-dmg.sh "$APP" "$DMG"
fi
# Before the tag: without the signing key there is nothing to release.
# After stapling, which rewrites the DMG that this signature covers.
./Scripts/make-appcast.sh "$APP" "$DMG" appcast.xml

echo "Tagging $TAG and publishing the release..."
git tag "$TAG"
# While Actions has no quota, this tag push and the release-published event
# below each leave a not-started run behind — harmless, but silence them with
#   gh workflow disable release.yml && gh workflow disable website.yml
# until quota returns (gh workflow enable ... to undo).
git push origin "$TAG"
# --notes-file is prepended to the generated notes, matching the workflow's
# body_path + generate_release_notes combination.
gh release create "$TAG" "$DMG" appcast.xml \
    --verify-tag \
    --title "$TAG" \
    --notes-file "$NOTES" \
    --generate-notes

echo "Bumping the Homebrew tap..."
./Scripts/update-homebrew-tap.sh "$VERSION" "$DMG"

echo "Mirroring the DMG into the site deploy..."
./Scripts/deploy-site.sh

echo "Released: https://github.com/shenxianpeng/keelhaven/releases/tag/$TAG"
echo "Download: https://keelhaven.app/downloads/$DMG (Pages rebuild takes ~1 min)"
