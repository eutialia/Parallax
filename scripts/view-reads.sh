#!/bin/bash
# Lists every package value and method the app reads or calls that no test reaches, matched by the
# compiler's index, and fails on one not in scripts/view-reads-baseline.txt or a listed one a test
# now reaches. Builds the app (iOS and tvOS, with its tests) and every package's tests with an
# index first, so run it through scripts/heavy.sh.
#   scripts/view-reads.sh                    check against the baseline
#   scripts/view-reads.sh --all              also print every read and the tests that reach it
#   scripts/view-reads.sh --write-baseline   accept today's list (only after closing what you can)
set -euo pipefail

if ! ROOT=$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel 2>/dev/null); then
    echo "ERROR: must be run inside a git checkout" >&2
    exit 1
fi

LOG=$(mktemp)
trap 'rm -f "$LOG"' EXIT
build() {
    "$@" > "$LOG" 2>&1 || { tail -30 "$LOG" >&2; echo "ERROR: $*" >&2; exit 1; }
}

DERIVED="$ROOT/.build/view-reads"
# tvOS builds the app alone, for its tvOS-only views: its tests are the ones iOS already built.
build xcodebuild -project "$ROOT/Parallax.xcodeproj" -scheme Parallax -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$DERIVED" COMPILER_INDEX_STORE_ENABLE=YES build-for-testing
build xcodebuild -project "$ROOT/Parallax.xcodeproj" -scheme Parallax -destination 'generic/platform=tvOS Simulator' \
    -derivedDataPath "$DERIVED" COMPILER_INDEX_STORE_ENABLE=YES build

build xcodebuild -project "$ROOT/Parallax.xcodeproj" -scheme Packages -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$DERIVED" COMPILER_INDEX_STORE_ENABLE=YES build-for-testing

exec python3 -I "$ROOT/scripts/view_reads.py" "$ROOT" "$ROOT/scripts/view-reads-baseline.txt" \
    "$DERIVED/Index.noindex/DataStore" "$@"
