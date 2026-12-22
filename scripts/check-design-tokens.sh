#!/bin/bash
# Rejects a style value written outside Parallax/Style. What counts is in check_design_tokens.py.
exec python3 -I "$(dirname "${BASH_SOURCE[0]}")/check_design_tokens.py"
