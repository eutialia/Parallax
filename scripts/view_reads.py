"""Every package value and method the app reads or calls, and whether a package test reaches it.

Reads the compiler's index (libIndexStore, from the selected Xcode), so a match is the exact
symbol, never a name: `controls.visible` in a view and `controls.visible` in a scenario count only
if both resolve to `PlayerTouchControls.visible`.

    python3 scripts/view_reads.py <repo root> <baseline> <index store>... [--all] [--write-baseline]

The stores come from `scripts/view-reads.sh`, which builds them. A store's units name their source
files, so one store may hold both sides; the app's references are the ones in `Parallax/` outside
`#if DEBUG` (the shipped app never runs those), a test's are the ones in a package's `Tests/`, a
`*TestSupport` module, or `ParallaxTests/`.

The baseline lists the reads no test reaches yet. A read missing from it fails the check, and so
does a listed read a test now reaches, so the list only shrinks.
"""
import ctypes
import pathlib
import subprocess
import sys
from collections import defaultdict


class StringRef(ctypes.Structure):
    _fields_ = [("data", ctypes.c_char_p), ("length", ctypes.c_size_t)]

    def text(self):
        return ctypes.string_at(self.data, self.length).decode() if self.length else ""


ROLE_DEFINITION = 1 << 1
ROLE_REFERENCE = 1 << 2
ROLE_READ = 1 << 3
ROLE_WRITE = 1 << 4
ROLE_CALL = 1 << 5
ROLE_IMPLICIT = 1 << 8
ROLE_CHILD_OF = 1 << 9
ROLE_ACCESSOR_OF = 1 << 15

KIND_NAMES = {
    15: "case",
    16: "method",
    17: "static method",
    18: "static method",
    19: "property",
    20: "static property",
    21: "static property",
}
DEPENDENCY_RECORD = 2


def load_library():
    developer = subprocess.run(["xcode-select", "-p"], capture_output=True, text=True, check=True).stdout.strip()
    lib = ctypes.CDLL(f"{developer}/Toolchains/XcodeDefault.xctoolchain/usr/lib/libIndexStore.dylib")
    p = ctypes.c_void_p
    signatures = {
        "indexstore_store_create": (p, [ctypes.c_char_p, ctypes.POINTER(p)]),
        "indexstore_error_get_description": (ctypes.c_char_p, [p]),
        "indexstore_store_units_apply_f": (ctypes.c_bool, [p, ctypes.c_uint, p, p]),
        "indexstore_unit_reader_create": (p, [p, ctypes.c_char_p, ctypes.POINTER(p)]),
        "indexstore_unit_reader_dispose": (None, [p]),
        "indexstore_unit_reader_dependencies_apply_f": (ctypes.c_bool, [p, p, p]),
        "indexstore_unit_dependency_get_kind": (ctypes.c_int, [p]),
        "indexstore_unit_dependency_get_name": (StringRef, [p]),
        "indexstore_unit_dependency_get_filepath": (StringRef, [p]),
        "indexstore_record_reader_create": (p, [p, ctypes.c_char_p, ctypes.POINTER(p)]),
        "indexstore_record_reader_dispose": (None, [p]),
        "indexstore_record_reader_occurrences_apply_f": (ctypes.c_bool, [p, p, p]),
        "indexstore_occurrence_get_symbol": (p, [p]),
        "indexstore_occurrence_get_roles": (ctypes.c_uint64, [p]),
        "indexstore_occurrence_get_line_col": (None, [p, ctypes.POINTER(ctypes.c_uint), ctypes.POINTER(ctypes.c_uint)]),
        "indexstore_occurrence_relations_apply_f": (ctypes.c_bool, [p, p, p]),
        "indexstore_symbol_relation_get_roles": (ctypes.c_uint64, [p]),
        "indexstore_symbol_relation_get_symbol": (p, [p]),
        "indexstore_symbol_get_usr": (StringRef, [p]),
        "indexstore_symbol_get_name": (StringRef, [p]),
        "indexstore_symbol_get_kind": (ctypes.c_int, [p]),
    }
    for name, (restype, argtypes) in signatures.items():
        fn = getattr(lib, name)
        fn.restype, fn.argtypes = restype, argtypes
    return lib


APPLIER = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)
UNIT_APPLIER = ctypes.CFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, StringRef)


def records(lib, store_path):
    """(record name, source path) for every record the store's units name."""
    error = ctypes.c_void_p()
    store = lib.indexstore_store_create(str(store_path).encode(), ctypes.byref(error))
    if not store:
        sys.exit(f"cannot open {store_path}: {lib.indexstore_error_get_description(error).decode()}")
    units = []
    lib.indexstore_store_units_apply_f(store, 0, None, UNIT_APPLIER(lambda _, name: units.append(name.text()) or True))
    found = {}
    for unit in units:
        reader = lib.indexstore_unit_reader_create(store, unit.encode(), ctypes.byref(error))
        if not reader:
            continue

        def dependency(_, dep):
            if lib.indexstore_unit_dependency_get_kind(dep) == DEPENDENCY_RECORD:
                found[lib.indexstore_unit_dependency_get_name(dep).text()] = lib.indexstore_unit_dependency_get_filepath(dep).text()
            return True

        lib.indexstore_unit_reader_dependencies_apply_f(reader, None, APPLIER(dependency))
        lib.indexstore_unit_reader_dispose(reader)
    return store, found


def occurrences(lib, store, record):
    """(usr, name, kind, roles, line, parent usr) for each occurrence in a record."""
    error = ctypes.c_void_p()
    reader = lib.indexstore_record_reader_create(store, record.encode(), ctypes.byref(error))
    if not reader:
        return []
    out = []

    def occurrence(_, occ):
        symbol = lib.indexstore_occurrence_get_symbol(occ)
        line, column = ctypes.c_uint(), ctypes.c_uint()
        lib.indexstore_occurrence_get_line_col(occ, ctypes.byref(line), ctypes.byref(column))
        parents = []

        def relation(_, rel):
            if lib.indexstore_symbol_relation_get_roles(rel) & (ROLE_CHILD_OF | ROLE_ACCESSOR_OF):
                parents.append(lib.indexstore_symbol_get_usr(lib.indexstore_symbol_relation_get_symbol(rel)).text())
            return True

        lib.indexstore_occurrence_relations_apply_f(occ, None, APPLIER(relation))
        out.append((
            lib.indexstore_symbol_get_usr(symbol).text(),
            lib.indexstore_symbol_get_name(symbol).text(),
            lib.indexstore_symbol_get_kind(symbol),
            lib.indexstore_occurrence_get_roles(occ),
            line.value,
            parents[0] if parents else None,
        ))
        return True

    lib.indexstore_record_reader_occurrences_apply_f(reader, None, APPLIER(occurrence))
    lib.indexstore_record_reader_dispose(reader)
    return out


def side(root, path):
    """Which side of the check a source file is on: the app, a package, a test, or neither."""
    try:
        rel = pathlib.Path(path).resolve().relative_to(root)
    except ValueError:
        return None, None
    if not (root / rel).exists():
        return None, None
    parts = rel.parts
    if parts[0] == "Parallax":
        return "app", str(rel)
    if parts[0] == "ParallaxTests":
        return "test", str(rel)
    if parts[0] == "Packages" and len(parts) > 3:
        if parts[2] == "Tests" or parts[3].endswith("TestSupport") or parts[3] == "ParallaxTestPolling":
            return "test", str(rel)
        if parts[2] == "Sources":
            return "package", str(rel)
    return None, None


def debug_lines(path):
    """The line numbers inside `#if DEBUG` blocks."""
    lines, stack = set(), []
    for number, line in enumerate(path.read_text().splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith("#if"):
            stack.append(stripped.startswith("#if DEBUG"))
        elif stripped.startswith(("#else", "#elseif")) and stack:
            stack[-1] = False
        elif stripped.startswith("#endif") and stack:
            stack.pop()
        elif any(stack):
            lines.add(number)
    return lines


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    root = pathlib.Path(args[0]).resolve()
    baseline_path = pathlib.Path(args[1])
    lib = load_library()
    debug = {}
    defined = {}                       # usr -> (name, kind, parent usr, file:line)
    names = {}                         # usr -> name, for parents
    app_reads = defaultdict(set)       # usr -> {file:line}
    tested = defaultdict(set)          # usr -> {test file}
    seen = set()
    for store_path in args[2:]:
        store, found = records(lib, store_path)
        for record, path in found.items():
            where, rel = side(root, path)
            if where is None or (record, where) in seen:
                continue
            seen.add((record, where))
            for usr, name, kind, roles, line, parent in occurrences(lib, store, record):
                names.setdefault(usr, name)
                if where == "package" and roles & ROLE_DEFINITION:
                    defined.setdefault(usr, (name, kind, parent, f"{rel}:{line}"))
                elif roles & ROLE_IMPLICIT or not roles & ROLE_REFERENCE:
                    continue
                elif where == "app":
                    if rel not in debug:
                        debug[rel] = debug_lines(root / rel)
                    if line not in debug[rel]:
                        app_reads[usr].add(f"{rel}:{line}")
                elif where == "test":
                    tested[usr].add(rel)

    rows = []
    for usr, sites in app_reads.items():
        if usr not in defined or not sites:
            continue
        name, kind, parent, declared = defined[usr]
        if kind not in KIND_NAMES:
            continue
        owner = names.get(parent, "?")
        rows.append((owner, name, KIND_NAMES[kind], sorted(sites), declared, sorted(tested.get(usr, ()))))

    def key(row):
        owner, name, _, _, declared, _ = row
        return f"{declared.rsplit(':', 1)[0]} {owner}.{name}"

    rows.sort(key=lambda r: (bool(r[5]), key(r)))
    untested = [r for r in rows if not r[5]]
    print(f"{len(rows)} package values and methods the app reads or calls; {len(rows) - len(untested)} reached by a test, {len(untested)} not.")

    if "--write-baseline" in sys.argv:
        baseline_path.write_text("".join(f"{key(r)}\n" for r in untested))
        print(f"Wrote {len(untested)} to {baseline_path}.")
        return 0

    known = {line for line in baseline_path.read_text().splitlines() if line and not line.startswith("#")} if baseline_path.exists() else set()
    new = [r for r in untested if key(r) not in known]
    reached = sorted(known - {key(r) for r in untested})
    for owner, name, kind, sites, declared, tests in new:
        print(f"\n  NEW  {owner}.{name}  ({kind}, {declared})")
        print(f"       read at {sites[0]}" + (f" and {len(sites) - 1} more" if len(sites) > 1 else ""))
    for line in reached:
        print(f"\n  NOW REACHED (or gone)  {line}")
    if "--all" in sys.argv:
        print("\nNot reached:")
        for r in untested:
            print(f"  {key(r)}  read at {r[3][0]}")
        print("\nReached:")
        for r in rows:
            if r[5]:
                print(f"  {key(r)} <- {', '.join(pathlib.Path(t).name for t in r[5][:3])}" + (" …" if len(r[5]) > 3 else ""))
    if new:
        print("\nA test should reach each NEW read: assert the value or call the method from a scenario.")
    if reached:
        print(f"\nRemove the NOW REACHED lines from {baseline_path}.")
    return 1 if new or reached else 0


if __name__ == "__main__":
    sys.exit(main())
