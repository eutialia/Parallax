#!/bin/bash
# A package's tests enter at its ends, so they need nothing the package keeps internal. Two kinds
# of test file may still import a package as testable:
#   - a file of property tests, named `...Properties.swift`, which may call an internal pure
#     function directly;
#   - a file that opens with `// No end reaches:` and names the real input that no case at an end
#     can produce.
# Every other test file that imports a package as testable is rejected.
#
# No test opens a real `UserDefaults` suite either; `InMemoryDefaults` stands in for the edge.
#
# Every package's tests are in Packages.xctestplan and in CI.xctestplan: one left out is never run,
# and the run passes.
#
# A package is checked once its tests meet the rule. Append it to PACKAGES then. The app's own
# test target, ParallaxTests, is held to the same rule: its adapter cases enter through
# `AppEnvironment.live()` and import the app without @testable.

set -euo pipefail

if ! REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null); then
    echo "ERROR: must be run inside a git checkout" >&2
    exit 1
fi

PACKAGES=(
    ParallaxCore
    ParallaxFeatures
    ParallaxFileBrowse
    ParallaxJellyfin
    ParallaxPlayback
    ParallaxSubtitles
)

for plan in Packages CI; do
    PLANNED=$(jq -r '.testTargets[] | select(.enabled != false) | .target.name' "$REPO_ROOT/$plan.xctestplan")
    for manifest in "$REPO_ROOT"/Packages/*/Package.swift; do
        pkg=$(basename "$(dirname "$manifest")")
        if ! grep -qx "${pkg}Tests" <<< "$PLANNED"; then
            echo "ERROR: $pkg's tests are not in $plan.xctestplan, so nothing runs them there" >&2
            exit 1
        fi
    done
done

TEST_DIRS=()
for pkg in "${PACKAGES[@]}"; do
    TEST_DIRS+=("$REPO_ROOT/Packages/$pkg/Tests")
done
TEST_DIRS+=("$REPO_ROOT/ParallaxTests")

FAILED=()
for TESTS_DIR in "${TEST_DIRS[@]}"; do
    if [ ! -d "$TESTS_DIR" ]; then
        echo "ERROR: $TESTS_DIR not found" >&2
        exit 1
    fi
    while IFS= read -r file; do
        case "$file" in
            *Properties.swift) continue ;;
        esac
        head -n 1 "$file" | grep -q '^// No end reaches:' && continue
        FAILED+=("${file#"$REPO_ROOT"/}")
    done < <(grep -rlE '^[[:space:]]*@testable[[:space:]]+import' --include='*.swift' "$TESTS_DIR" || true)
done

PREFERENCES=$(grep -rnE 'UserDefaults\(suiteName|removePersistentDomain' --include='*.swift' "${TEST_DIRS[@]}" "$REPO_ROOT"/Packages/*/Sources/*TestSupport | grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' || true)
if [ -n "$PREFERENCES" ]; then
    echo ""
    echo "ERROR: these tests open a real defaults suite:"
    echo ""
    echo "$PREFERENCES" | sed "s|$REPO_ROOT/|  |"
    echo ""
    echo "Use InMemoryDefaults from ParallaxCoreTestSupport. cfprefsd keeps every suite's plist after"
    echo "removePersistentDomain and holds a descriptor per emptied suite, so a fast run starves the Mac."
    echo ""
    exit 1
fi

if [ "${#FAILED[@]}" -ne 0 ]; then
    echo ""
    echo "ERROR: these test files import a package as testable:"
    echo ""
    printf '  %s\n' "${FAILED[@]}"
    echo ""
    echo "Enter at the package's ends instead. A property test goes in a file named ...Properties.swift."
    echo "A test of an input no end can produce opens with '// No end reaches:' and names that input."
    echo ""
    exit 1
fi

exit 0
