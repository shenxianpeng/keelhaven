#!/bin/bash
# Prints the hand-written part of a GitHub Release body: the notes for that
# version, then how to install it. GitHub adds the list of pull requests
# below. Both release paths (release.yml, release-local.sh) run this before
# they build, so a release without notes stops there.
#
# The notes are docs/release-notes/v<version>.md, in the one format that
# docs/RELEASING.md § Release notes describes. This script enforces it.
#
# Usage: release-notes.sh <version> [--notarized]
#   --notarized  leave out the install section: it is about first launch of
#                an app Apple has not notarized
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-}"
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Usage: release-notes.sh <version> [--notarized]   e.g. release-notes.sh 0.2.0" >&2
    exit 1
fi
FILE="docs/release-notes/v$VERSION.md"

if [[ ! -f "$FILE" ]]; then
    echo "No release notes for $VERSION: copy docs/release-notes/TEMPLATE.md to $FILE, fill it in and merge it to main first." >&2
    exit 1
fi

# One line per paragraph and per highlight: a release page shows every line
# break in the source. The length limits keep it something people read.
PROBLEMS=$(awk '
    /TODO/ { print "line " NR ": still has a TODO from the template" }
    /^#/ {
        if ($0 == "## When you update" && !update && !highlights) update = 1
        else if ($0 == "## Highlights" && !highlights) highlights = 1
        else print "line " NR ": unexpected heading \"" $0 "\" (only \"## When you update\", then \"## Highlights\")"
        next
    }
    /^[[:space:]]*$/ { next }
    !update && !highlights { print "line " NR ": text before the first heading"; next }
    !highlights { updateLength += length($0); next }
    /^- \*\*[^*]+\*\* [^ ]/ {
        count++
        if (length($0) > 140) print "line " NR ": " length($0) " characters, a highlight has at most 140"
        next
    }
    { print "line " NR ": a highlight is one line, \"- **What changed.** What it means.\"" }
    END {
        if (!highlights) print "no \"## Highlights\" section"
        else if (count < 1 || count > 4) print count + 0 " highlights, expected 1 to 4"
        if (update && !updateLength) print "\"## When you update\" is empty: leave the section out"
        if (updateLength > 300) print "\"## When you update\" has " updateLength " characters, at most 300"
    }
' "$FILE")
if [[ -n "$PROBLEMS" ]]; then
    echo "$FILE does not follow docs/RELEASING.md § Release notes:" >&2
    echo "$PROBLEMS" >&2
    exit 1
fi

cat "$FILE"
if [[ "${2:-}" != "--notarized" ]]; then
    printf '\n## Install\n\n'
    cat Scripts/first-launch-note.md
fi
