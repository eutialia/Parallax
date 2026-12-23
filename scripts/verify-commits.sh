#!/bin/bash
# Checks each commit of this branch on its own: the app's tests pass on iOS, the app builds for
# tvOS, the drift checks pass, and so do the tests of the packages the commit changed.
# Usage: scripts/verify-commits.sh [base]    (default origin/main)
#
# A PR is merged by rebase, so a commit that needs the next one to build breaks main.
# Takes the machine lock itself, one job at a time. Don't wrap it in scripts/heavy.sh.
set -euo pipefail

ROOT=$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)
BASE=${1:-origin/main}
HEAVY="$ROOT/scripts/heavy.sh"
DERIVED=/tmp/dd-verify-commits
LOGS=$(mktemp -d /tmp/verify-commits.XXXXXX)
TREE="$LOGS/tree"

COMMITS=$(git -C "$ROOT" rev-list --reverse "$BASE..HEAD")
[ -n "$COMMITS" ] || { echo "no commits after $BASE" >&2; exit 1; }

git -C "$ROOT" worktree add -q --detach "$TREE" HEAD
trap 'git -C "$ROOT" worktree remove --force "$TREE"' EXIT
cp "$ROOT/Config/Signing.local.xcconfig" "$TREE/Config/"
cd "$TREE"

FAILED=0
for commit in $COMMITS; do
    git checkout -q --detach "$commit"
    short=${commit:0:8}
    failures=()
    attempt() {
        local name=$1
        shift
        "$@" > "$LOGS/$short-$name.log" 2>&1 || failures+=("$name")
    }
    attempt ios "$HEAVY" xcodebuild -scheme Parallax -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath "$DERIVED" test
    attempt tvos "$HEAVY" xcodebuild -scheme Parallax -destination 'generic/platform=tvOS Simulator' -derivedDataPath "$DERIVED" build
    for check in scripts/check-*.sh; do
        attempt "$(basename "$check" .sh)" "$check"
    done
    for package in $(git diff --name-only "$commit~1" "$commit" -- Packages | cut -d/ -f2 | sort -u); do
        attempt "$package" env ONLY="$package" "$HEAVY" scripts/verify.sh
    done
    subject=$(git log -1 --format=%s)
    if [ ${#failures[@]} -eq 0 ]; then
        echo "ok    $short $subject"
    else
        echo "FAIL  $short $subject: ${failures[*]}"
        FAILED=1
    fi
done
echo "logs: $LOGS"
exit $FAILED
