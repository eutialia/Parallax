#!/usr/bin/env python3
"""Breaks production code one change at a time and reports which cases notice.

Usage: scripts/mutate.py <package> <breaks.json>
       scripts/mutate.py ParallaxTests <breaks.json>

Takes the machine lock for one break at a time. Don't wrap it in scripts/heavy.sh.

<breaks.json> is a list of breaks:

    [{"name": "a sidecar fetch is never cached",
      "file": "Sources/ParallaxSubtitles/SubtitleDisplay.swift",
      "old": "self?.cache[url] = (data, format)\n",
      "new": "",
      "filter": "SubtitleDisplayTests"}]

A break that only shows when two guards fail together lists them instead of one file:

    {"name": "the exit fence and its play guard", "filter": "PlayerTransportScenarios",
     "edits": [{"file": "...", "old": "...", "new": "..."},
               {"file": "...", "old": "...", "new": "..."}]}

`file` is relative to Packages/<package>. `old` must occur exactly once in it. `filter` is a Swift
type name, or `Type/function()`; omit it to run the whole target. Each break is applied, its cases
run, and the file is restored before the next one, also when the run is interrupted. A break that
every case survives is a branch no case proves.

`ParallaxTests` names the app's test target instead of a package: `file` is relative to the
repository, and the cases run on the iOS simulator.

Prints one row per break: CAUGHT with the failing cases, SURVIVED, BUILD ERROR, TIMEOUT, or NO TESTS
when the filter matches none, which xcodebuild calls a success. Exits 1 when any break survived or
ran no tests.
"""
import contextlib
import fcntl
import json
import os
import pathlib
import re
import signal
import subprocess
import sys

TIMEOUT_SECONDS = 900
APP_TESTS = "ParallaxTests"
SIMULATOR = "iPhone 18 Pro"


def test_command(target: str, test_filter: str | None) -> list[str]:
    scheme, destination, bundle = (
        ("Parallax", f"platform=iOS Simulator,name={SIMULATOR}", APP_TESTS) if target == APP_TESTS
        else (target, "platform=macOS,arch=arm64", f"{target}Tests"))
    return (["nice", "-n", "10", "xcodebuild", "test", "-scheme", scheme, "-destination", destination,
             "-xcconfig", "Config/CompilationCache.xcconfig", "-derivedDataPath", ".build/dd"]
            + ([f"-only-testing:{bundle}/{test_filter}"] if test_filter else []))


def run(repo: pathlib.Path, command: list[str]) -> tuple[str, str]:
    # Its own process group: a test process left running holds the host's encoder sessions for
    # every later run.
    process = subprocess.Popen(command, cwd=repo, env=os.environ | {"PWD": str(repo)},
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                               start_new_session=True)
    try:
        stdout, _ = process.communicate(timeout=TIMEOUT_SECONDS)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.communicate()
        return "TIMEOUT", ""
    except BaseException:
        os.killpg(process.pid, signal.SIGKILL)
        raise
    output = re.sub(r"\x1b\[[0-9;]*m", "", stdout)
    failed = sorted(set(re.findall(r'✘ Test (?!run with)"?([^"\n]{0,80})', output)))
    if failed:
        return "CAUGHT", "; ".join(failed)
    if process.returncode != 0 and "error:" in output:
        errors = re.findall(r"error: (.{0,120})", output)
        return "BUILD ERROR", errors[0] if errors else ""
    if process.returncode != 0:
        return "CAUGHT", "the run failed"
    if "Test run with" not in output:
        return "NO TESTS", "the filter matches nothing"
    return "SURVIVED", ""


@contextlib.contextmanager
def machine_lock(job: str):
    """The lock scripts/heavy.sh takes. Held here from before the edit until the file is restored, so
    a build waiting its turn in this checkout never compiles the break."""
    if "PARALLAX_HEAVY" in os.environ:
        yield
        return
    with open("/tmp/parallax-heavy.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        pathlib.Path("/tmp/parallax-heavy.holder").write_text(f"mutate.py {job}\n")
        yield


def edits(item: dict) -> list[dict]:
    return item.get("edits") or [{key: item[key] for key in ("file", "old", "new")}]


@contextlib.contextmanager
def booted_simulator():
    """xcodebuild boots a simulator that is shut down, and shuts it down again, on every break."""
    simctl = [str(pathlib.Path(__file__).with_name("heavy.sh")), "xcrun", "simctl"]
    booted = subprocess.run([*simctl, "boot", SIMULATOR], stderr=subprocess.DEVNULL).returncode == 0
    try:
        yield
    finally:
        if booted:
            subprocess.run([*simctl, "shutdown", SIMULATOR], check=True)


def try_break(repo: pathlib.Path, package_dir: pathlib.Path, target: str, item: dict) -> tuple[str, str]:
    originals = {path: path.read_text() for path in {package_dir / edit["file"] for edit in edits(item)}}
    try:
        for edit in edits(item):
            path = package_dir / edit["file"]
            path.write_text(path.read_text().replace(edit["old"], edit["new"]))
        return run(repo, test_command(target, item.get("filter")))
    finally:
        for path, original in originals.items():
            path.write_text(original)


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    repo = pathlib.Path(subprocess.check_output(
        ["git", "-C", str(pathlib.Path(__file__).parent), "rev-parse", "--show-toplevel"],
        text=True).strip())
    package_dir = repo if sys.argv[1] == APP_TESTS else repo / "Packages" / sys.argv[1]
    breaks = json.loads(pathlib.Path(sys.argv[2]).read_text())

    for item in breaks:
        for edit in edits(item):
            count = (package_dir / edit["file"]).read_text().count(edit["old"])
            if count != 1:
                print(f"ERROR: {item['name']}: `old` occurs {count} times in {edit['file']}",
                      file=sys.stderr)
                return 2

    # Exits through every `finally`, so a stopped run restores the file and shuts its simulator down.
    for stop in (signal.SIGINT, signal.SIGTERM):
        signal.signal(stop, lambda signum, frame: sys.exit(130))

    survived = False
    rows = []
    with booted_simulator() if sys.argv[1] == APP_TESTS else contextlib.nullcontext():
        for item in breaks:
            with machine_lock(item["name"]):
                verdict, detail = try_break(repo, package_dir, sys.argv[1], item)
            survived |= verdict in ("SURVIVED", "NO TESTS")
            rows.append((verdict, item["name"], detail))
            print(f"{verdict:<12} {item['name']}" + (f"  [{detail}]" if detail else ""), flush=True)

    print()
    for verdict in ("CAUGHT", "SURVIVED", "BUILD ERROR", "TIMEOUT", "NO TESTS"):
        print(f"{verdict}: {sum(1 for row in rows if row[0] == verdict)}")
    return 1 if survived else 0


if __name__ == "__main__":
    sys.exit(main())
