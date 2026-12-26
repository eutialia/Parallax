#!/bin/bash
# Package code reaches the clock, preferences, network and device only through what it is handed
# (AppEnvironment and the parameters it feeds), so a test can set up any situation by faking those.
# A direct read of the wall clock, `UserDefaults.standard`, a shared session, the process or the
# locale is a situation no test can make, and is rejected here.
#
# Exempt: test support modules, comment lines, and `#if DEBUG` blocks (the shipped app never runs
# them). A file that IS a live edge, handed in by `AppEnvironment.live()` or read only into the
# diagnostics file, is listed in ALLOWED with its reason.

set -euo pipefail

if ! ROOT=$(git rev-parse --show-toplevel 2>/dev/null); then
    echo "ERROR: must be run inside a git checkout" >&2
    exit 1
fi

exec python3 -I - "$ROOT" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])

DIRECT = re.compile(
    r"\bDate\(\)|\bDate\.now\b|\bDate\.init\b|\bDate\(timeIntervalSinceNow:|\b(Continuous|Suspending)Clock(\(\)|\.now\b)|\.(continuous|suspending)\b"
    r"|\bUserDefaults\.standard\b|\bUserDefaults\s*=\s*\.standard\b|\bdefaults:\s*\.standard\b"
    r"|\bURLSession\.shared\b|\bTask\.sleep\b|\bNWPathMonitor\(|\bProcessInfo\.processInfo\b"
    r"|\bBundle\.main\b|\bLocale\.current\b|\bTimeZone\.current\b|\bCalendar\.current\b"
)

ALLOWED = {
    "ParallaxCore/Sources/ParallaxCore/Reachability/NWPathReachabilityMonitor.swift":
        "the live reachability edge AppEnvironment.live() hands in",
    "ParallaxCore/Sources/ParallaxCore/Diagnostics/DiagnosticsVitals.swift":
        "live process readings, written only to the diagnostics file",
    "ParallaxCore/Sources/ParallaxCore/Diagnostics/DiagnosticsLog.swift":
        "the session header's bundle and OS facts, written only to the diagnostics file",
    "ParallaxCore/Sources/ParallaxCore/Models/TrackDisplay.swift":
        "language names follow the device's language; a test sees the host's",
    "ParallaxJellyfin/Sources/ParallaxJellyfin/Services/LANServerDiscovery.swift":
        "the live LAN broadcast AppEnvironment.live() hands in, timed by its own socket wait",
    "ParallaxPlayback/Sources/ParallaxPlayback/Engine/AVKitTrackNaming.swift":
        "AVFoundation names an undetermined track in the device's language",
}

def is_test_support(path):
    module = path.relative_to(root / "Packages").parts[2]
    return module.endswith("TestSupport") or module == "ParallaxTestPolling"

hits = []
for path in sorted((root / "Packages").glob("*/Sources/**/*.swift")):
    if is_test_support(path):
        continue
    rel = str(path.relative_to(root / "Packages"))
    if rel in ALLOWED:
        continue
    ifs = []
    for number, line in enumerate(path.read_text().splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith("#if"):
            ifs.append(bool(re.match(r"#if\s+DEBUG\b", stripped)))
            continue
        if stripped.startswith(("#else", "#elseif")):
            if ifs:
                ifs[-1] = False
            continue
        if stripped.startswith("#endif"):
            if ifs:
                ifs.pop()
            continue
        if any(ifs) or stripped.startswith("//"):
            continue
        if DIRECT.search(line):
            hits.append(f"  Packages/{rel}:{number}: {stripped}")

if hits:
    print("\nERROR: package code reads an edge directly:\n")
    print("\n".join(hits))
    print("\nTake it from AppEnvironment or a parameter the app fills from it: the clock (`clock`,")
    print("`now`), `defaults`, the URL session, the device facts. A test can then fake it.\n")
    sys.exit(1)
PY
