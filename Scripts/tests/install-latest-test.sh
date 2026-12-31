#!/bin/bash
# Which build does Scripts/install-latest.sh agree to install?
#   ./Scripts/tests/install-latest-test.sh        (or: make test-scripts)
#
# Nothing here reaches GitHub or installs anything. A stand-in `gh` answers
# the two API calls the script makes from the JSON files under
# fixtures/install-latest/, and the script is sourced, which stops it before
# its download and install steps.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT="$HERE/../install-latest.sh"
FIXTURES="$HERE/fixtures/install-latest"

if ! command -v jq >/dev/null; then
    echo "This test needs jq (brew install jq)." >&2
    exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# `gh api <path> --jq <filter>` only, which is all find_artifact uses. The
# artifact list comes from $ARTIFACTS, a run from fixtures/…/run-<id>.json.
mkdir "$WORK/bin"
cat > "$WORK/bin/gh" <<'GH'
#!/bin/bash
set -euo pipefail
[[ "$1" == "api" && "$3" == "--jq" ]] || { echo "fake gh: unexpected call: $*" >&2; exit 1; }
case "$2" in
    repos/shenxianpeng/keelhaven/actions/artifacts\?*) file="$ARTIFACTS" ;;
    repos/shenxianpeng/keelhaven/actions/runs/*)       file="$FIXTURES/run-${2##*/}.json" ;;
    *) echo "fake gh: unexpected path: $2" >&2; exit 1 ;;
esac
[[ -f "$file" ]] || { echo "fake gh: HTTP 404 for $2" >&2; exit 1; }
jq -r "$4" "$file"
GH
chmod +x "$WORK/bin/gh"

# What find_artifact prints for one artifact list, on an Apple silicon Mac.
chosen() {
    (
        export PATH="$WORK/bin:$PATH" FIXTURES ARTIFACTS="$FIXTURES/$1"
        # The script reads its options from "$@", which a sourced file shares.
        set --
        # shellcheck source=/dev/null
        source "$SCRIPT"
        VARIANT="apple-silicon"
        find_artifact
    )
}

FAILED=0
expect() {
    local name="$1" want="$2" got="$3"
    if [[ "$got" == "$want" ]]; then
        echo "ok    $name"
    else
        echo "FAIL  $name"
        echo "      expected: '${want}'"
        echo "      got:      '${got}'"
        FAILED=1
    fi
}

# The newest artifact in this list was uploaded by a pull request from a fork
# whose branch is also called "main"; the one after it by this repository's
# own CI on main, not by build-app.yml. The build to install is the third.
expect "skips a fork's artifact and another workflow's, takes the newest real build" \
    "9003 3333333333333333333333333333333333333333" \
    "$(chosen artifacts.json)"

expect "installs nothing when the only artifact comes from a fork" \
    "" \
    "$(chosen artifacts-fork-only.json)"

# The list says this repository built it; the run it names says a fork did.
expect "asks the run itself, not only the artifact list" \
    "" \
    "$(chosen artifacts-list-disagrees-with-run.json)"

expect "has nothing to offer when there are no artifacts" \
    "" \
    "$(chosen artifacts-none.json)"

# GitHub does not answer for the newest build's run (no run-9009.json, so the
# stand-in gh fails). The build after it is a real one, but taking it would
# install an older Keelhaven without a word. The script has to stop instead.
status=0
got=$(chosen artifacts-newest-run-unreachable.json 2>"$WORK/stderr") || status=$?
expect "stops when it cannot ask about a run, and does not fall back to an older build" \
    "status 1, chose '', said: Could not ask GitHub about run 9009, so this cannot tell which build to install. Try again." \
    "status $status, chose '$got', said: $(cat "$WORK/stderr")"

exit "$FAILED"
