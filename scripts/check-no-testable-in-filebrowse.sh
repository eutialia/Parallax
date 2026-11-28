#!/bin/bash
# Rejects `@testable import` in ParallaxFileBrowse's tests. Its cases enter where
# ParallaxFeatures and the app do, so a test that needs an internal is testing how the
# package is built, and production code then keeps members only tests use.

set -euo pipefail

if ! REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null); then
    echo "ERROR: must be run inside a git checkout" >&2
    exit 1
fi

TESTS_DIR="$REPO_ROOT/Packages/ParallaxFileBrowse/Tests"

if [ ! -d "$TESTS_DIR" ]; then
    echo "ERROR: $TESTS_DIR not found" >&2
    exit 1
fi

MATCHES=$(grep -rnE '^[[:space:]]*@testable[[:space:]]+import' --include='*.swift' "$TESTS_DIR" || true)

if [ -n "$MATCHES" ]; then
    echo ""
    echo "ERROR: @testable import in ParallaxFileBrowse's tests."
    echo ""
    echo "$MATCHES"
    echo ""
    echo "Test the behavior through the package's public face, or as a property of a public pure function."
    echo ""
    exit 1
fi

exit 0
