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

# Per checkout, so worktrees running this at once keep their indexes apart.
SCRATCH="/tmp/view-reads-$(basename "$ROOT")"
DERIVED="$SCRATCH/dd"
# The app's tests run on iOS only, so tvOS builds the app alone, for its tvOS-only views.
build xcodebuild -project "$ROOT/Parallax.xcodeproj" -scheme Parallax -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$DERIVED" COMPILER_INDEX_STORE_ENABLE=YES build-for-testing
build xcodebuild -project "$ROOT/Parallax.xcodeproj" -scheme Parallax -destination 'generic/platform=tvOS Simulator' \
    -derivedDataPath "$DERIVED" COMPILER_INDEX_STORE_ENABLE=YES build

STORES=("$DERIVED/Index.noindex/DataStore")
for dir in "$ROOT"/Packages/*/; do
    [ -f "$dir/Package.swift" ] || continue
    name=$(basename "$dir")
    build swift build --package-path "$dir" --build-tests --enable-index-store --scratch-path "$SCRATCH/idx-$name"
    STORES+=("$SCRATCH/idx-$name/out/Products/Debug/index/store")
done

exec python3 -I "$ROOT/scripts/view_reads.py" "$ROOT" "$ROOT/scripts/view-reads-baseline.txt" "${STORES[@]}" "$@"
