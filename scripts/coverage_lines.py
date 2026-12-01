#!/usr/bin/env python3
"""Line coverage from `llvm-cov export` JSON, for scripts/coverage.sh.

    coverage_lines.py export <codecov.json> <Packages dir> <out.lines.json>
    coverage_lines.py summary <coverage dir> <package...>

`export` keeps, for every file under Packages/<package>/Sources/<package>/, the lines llvm-cov
counts and the lines that ran. Lines are computed from the export's segments the way llvm-cov's
LineCoverageStats computes them, so they match the per-line records of `llvm-cov export
-format=lcov`. Those can be fewer than the file summary's line count, which counts a line once per
function that spans it.
`summary` reads every package's lines file and prints, per package, the coverage from its own tests
and the union over every package's tests.
"""
import json
import os
import sys


def line_stats(segments):
    """Maps each counted line to whether it ran, as llvm-cov's LineCoverageStats does."""
    lines = {}
    if not segments:
        return lines
    wrapped = None
    index = 0
    first, last = segments[0][0], segments[-1][0]
    for line in range(first, last + 1):
        starts = []
        while index < len(segments) and segments[index][0] == line:
            starts.append(segments[index])
            index += 1
        # A segment is [line, column, count, has_count, is_region_entry, is_gap_region].
        region_starts = [s for s in starts if s[3] and s[4] and not s[5]]
        skipped = bool(starts) and not starts[0][3] and starts[0][4]
        mapped = not skipped and ((wrapped is not None and wrapped[3]) or bool(region_starts))
        if mapped:
            count = wrapped[2] if wrapped is not None else 0
            for s in region_starts:
                count = max(count, s[2])
            lines[line] = count > 0
        if starts:
            wrapped = starts[-1]
    return lines


def export(codecov, packages_dir, out):
    packages_dir = os.path.realpath(packages_dir) + "/"
    files = {}
    for entry in json.load(open(codecov))["data"][0]["files"]:
        name = os.path.realpath(entry["filename"])
        if not name.startswith(packages_dir):
            continue
        parts = name[len(packages_dir):].split("/")
        if len(parts) < 4 or parts[1] != "Sources" or parts[2] != parts[0]:
            continue
        stats = line_stats(entry["segments"])
        files["/".join(parts)] = {
            "counted": sorted(stats),
            "ran": sorted(line for line, ran in stats.items() if ran),
        }
    json.dump(files, open(out, "w"))


def summary(directory, packages):
    own = {}
    union = {}
    for pkg in packages:
        path = os.path.join(directory, f"{pkg}.lines.json")
        if not os.path.exists(path):
            continue
        for name, stats in json.load(open(path)).items():
            entry = union.setdefault(name, {"counted": set(), "ran": set()})
            entry["counted"] |= set(stats["counted"])
            entry["ran"] |= set(stats["ran"])
            if name.split("/")[0] == pkg:
                own[name] = stats
    failed_path = os.path.join(directory, "failed")
    failed = set(open(failed_path).read().split()) if os.path.exists(failed_path) else set()

    rows, per_file = [], []
    for pkg in packages:
        names = sorted(n for n in union if n.split("/")[0] == pkg)
        counted = sum(len(union[n]["counted"]) for n in names)
        own_ran = sum(len(own[n]["ran"]) for n in names if n in own)
        any_ran = sum(len(union[n]["ran"]) for n in names)
        for n in names:
            per_file.append({"file": n, "counted": len(union[n]["counted"]),
                             "own": len(own[n]["ran"]) if n in own else 0,
                             "any": len(union[n]["ran"])})
        rows.append({"package": pkg, "lines": counted, "own": own_ran, "any": any_ran,
                     "own_percent": round(100 * own_ran / counted, 1) if counted else 0.0,
                     "any_percent": round(100 * any_ran / counted, 1) if counted else 0.0,
                     "failed": pkg in failed})
    json.dump(rows, open(os.path.join(directory, "summary.json"), "w"), indent=1)
    json.dump(per_file, open(os.path.join(directory, "files.json"), "w"), indent=1)

    print()
    print(f"{'package':<20} {'lines':>7} {'own tests':>10} {'any test':>10}")
    for r in rows:
        note = "  (tests failed)" if r["failed"] else ""
        print(f"{r['package']:<20} {r['lines']:>7} {r['own_percent']:>9}% {r['any_percent']:>9}%{note}")
    total = sum(r["lines"] for r in rows)
    if total:
        own_total = sum(r["own"] for r in rows)
        any_total = sum(r["any"] for r in rows)
        print(f"{'all':<20} {total:>7} {round(100 * own_total / total, 1):>9}% "
              f"{round(100 * any_total / total, 1):>9}%")


if __name__ == "__main__":
    if sys.argv[1] == "export":
        export(*sys.argv[2:5])
    else:
        summary(sys.argv[2], sys.argv[3:])
