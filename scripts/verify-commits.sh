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
SIMULATOR='iPhone 18 Pro'
mkdir -p "$ROOT/.build"
LOGS=$(mktemp -d "$ROOT/.build/verify-commits.XXXXXX")
TREE="$LOGS/tree"

COMMITS=$(git -C "$ROOT" rev-list --reverse "$BASE..HEAD")
[ -n "$COMMITS" ] || { echo "no commits after $BASE" >&2; exit 1; }

git -C "$ROOT" worktree add -q --detach "$TREE" HEAD
BOOTED=false
finish() {
    cd "$ROOT"
    git -C "$ROOT" worktree remove --force "$TREE"
    if $BOOTED; then "$HEAVY" xcrun simctl shutdown "$SIMULATOR"; fi
}
trap finish EXIT
cp "$ROOT/Config/Signing.local.xcconfig" "$TREE/Config/"
cd "$TREE"

BUILD=("$HEAVY" xcodebuild -xcconfig Config/CompilationCache.xcconfig -derivedDataPath .build/dd)

# xcodebuild boots a simulator that is shut down, and shuts it down again, on every commit.
# This fails when the simulator is already booted, and then it stays booted after this run.
if "$HEAVY" xcrun simctl boot "$SIMULATOR" 2>/dev/null; then BOOTED=true; fi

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
    attempt ios "${BUILD[@]}" -scheme Parallax -destination "platform=iOS Simulator,name=$SIMULATOR" test
    attempt tvos "${BUILD[@]}" -scheme Parallax -destination 'generic/platform=tvOS Simulator' build
    for check in scripts/check-*.sh; do
        attempt "$(basename "$check" .sh)" "$check"
    done
    for package in $(git diff --name-only "$commit~1" "$commit" -- Packages | cut -d/ -f2 | sort -u); do
        attempt "$package" "${BUILD[@]}" -scheme "$package" -destination 'platform=macOS,arch=arm64' test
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
