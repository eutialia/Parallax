#!/bin/bash
# Runs each package's tests with code coverage and prints the line coverage of its own sources.
# Usage: scripts/coverage.sh                    every package
#        ONLY=ParallaxCore scripts/coverage.sh  one package
#
# Counted: each package's library sources under Sources/<package>/. Not counted: test-support
# targets, C targets, and outside dependencies. Two numbers per package: the lines its own tests
# run, and the lines any package's tests run (a ParallaxFeatures scenario runs ParallaxJellyfin's
# code, for one). Per-file numbers go to .build/coverage/files.json under the repo root, the
# summary to .build/coverage/summary.json.
set -euo pipefail

if ! REPO_ROOT=$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel 2>/dev/null); then
    echo "ERROR: must be run inside a git checkout" >&2
    exit 1
fi

PACKAGES=(
    ParallaxCore
    ParallaxJellyfin
    ParallaxFileBrowse
    ParallaxPlayback
    ParallaxSubtitles
    ParallaxFeatures
)
if [ -n "${ONLY:-}" ]; then
    case " ${PACKAGES[*]} " in
        *" $ONLY "*) PACKAGES=("$ONLY") ;;
        *) echo "ERROR: ONLY=$ONLY is not one of: ${PACKAGES[*]}" >&2; exit 1 ;;
    esac
fi

OUT="$REPO_ROOT/.build/coverage"
mkdir -p "$OUT"
rm -f "$OUT/failed"
FAILED=0

for pkg in "${PACKAGES[@]}"; do
    echo "==> $pkg"
    dir="$REPO_ROOT/Packages/$pkg"
    # A failing run still leaves its coverage, and it is counted: the summary marks the package.
    if ! (cd "$dir" && swift test --enable-code-coverage >"$OUT/$pkg.log" 2>&1); then
        echo "FAIL  $pkg: tests failed, see $OUT/$pkg.log" >&2
        FAILED=1
        echo "$pkg" >>"$OUT/failed"
    fi
    grep -E "Test run with [0-9]+ tests" "$OUT/$pkg.log" | tail -1 || true
    codecov=$(cd "$dir" && swift test --show-codecov-path)
    # swift test writes the export only for a run that passed.
    if [ ! -f "$codecov" ]; then
        echo "FAIL  $pkg: no coverage export, so it is left out of the summary" >&2
        rm -f "$OUT/$pkg.lines.json"
        continue
    fi
    python3 "$REPO_ROOT/scripts/coverage_lines.py" export "$codecov" "$REPO_ROOT/Packages" "$OUT/$pkg.lines.json"
done

python3 "$REPO_ROOT/scripts/coverage_lines.py" summary "$OUT" "${PACKAGES[@]}"

exit "$FAILED"
