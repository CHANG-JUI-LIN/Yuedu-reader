#!/usr/bin/env python3
"""Mechanical checks for the app's Swift conventions, with a debt baseline that may only shrink.

  python3 scripts/check_conventions.py                    fail if any file has more violations
                                                          than scripts/check_conventions_baseline.json
  python3 scripts/check_conventions.py --list             print every current violation, baselined ones too
  python3 scripts/check_conventions.py --update-baseline  rewrite the baseline from current counts;
                                                          refused if any count would go up

Checks run line by line over *.swift. A match after a `//` or `///` comment start on its
line does not count. One line counts once per check.

  tab-root-title      Modules/, Targets/
                      `rootTabTitle(` outside TAB_ROOT_TITLE_FILES (the five tab roots and the
                      modifier's own file). No debt: any other call fails.
  title-display-mode  Modules/, Targets/
                      `.navigationBarTitleDisplayMode(` / `.toolbarTitleDisplayMode(` with
                      `.large`, `.automatic` or `.inlineLarge`.
  hardcoded-style     Modules/Features/, Modules/SharedUI/ (not Modules/SharedUI/DesignSystem/)
                      `Color(red:`, `Color(.sRGB`, `UIColor(red:`, `.font(.system(`, `Font.system(`.
  silent-try          Modules/Core/BookSource/, Modules/Core/RuleEngine/, Modules/Services/Network/,
                      Modules/Services/Online/, Modules/Services/RSS/, Modules/Services/OPDS/
                      `try?`.
  timing-wait         Modules/, Targets/
                      `Task.sleep(`, `asyncAfter(`.
  silent-read         Modules/, Targets/
                      `try?` on a line that reads or decodes: `.decode(`, `Data(contentsOf`,
                      `String(contentsOf`, `contentsOfFile`, `PropertyListSerialization`,
                      `JSONSerialization.jsonObject`. A read that fails is not an empty store:
                      a store reads its own data through `StoredFile` / `StoredDefaults`.

A justified line is exempt when it, or the line above it, carries
`// convention-allow: <check-id> <reason>` — the reason is required.

The baseline maps each debt-tracked check to {repo-relative path: violation count}. A file may
not go over its count, and a file not in it may have no violations. Paths are resolved from this
script's location, so it runs from any directory.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import sys
from collections import defaultdict
from dataclasses import dataclass
from typing import Dict, FrozenSet, Iterator, List, Optional, Pattern, Tuple

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(SCRIPT_DIR)
BASELINE_RELPATH = "scripts/check_conventions_baseline.json"
SCAN_ROOTS = ("Modules", "Targets")

# The only files that may call `rootTabTitle(_:onScroll:)`: the five tab roots, and the file
# that defines the modifier and previews it.
TAB_ROOT_TITLE_FILES = frozenset({
    "Modules/Features/Bookshelf/HomeView.swift",            # 書架
    "Modules/Features/Explore/Home/ExploreHome.swift",      # 探索
    "Modules/Features/Library/LibraryTabRoot.swift",        # 資源庫
    "Modules/Features/Settings/ProfileView.swift",          # 設定 (`struct SettingsView`)
    "Modules/Features/Search/BookSearchView.swift",         # 搜索, only where `isTabRoot`
    "Modules/SharedUI/Components/RootTabTitle.swift",       # definition and #Preview
})


@dataclass(frozen=True)
class Check:
    id: str
    message: str
    pattern: Pattern[str]
    include: Tuple[str, ...]
    exclude: Tuple[str, ...] = ()
    allowlist: Optional[FrozenSet[str]] = None
    debt: bool = True

    def applies_to(self, path: str) -> bool:
        if self.allowlist is not None and path in self.allowlist:
            return False
        if any(_under(path, d) for d in self.exclude):
            return False
        return any(_under(path, d) for d in self.include)


CHECKS = (
    Check(
        id="tab-root-title",
        message="only the five tab roots (書架, 探索, 資源庫, 設定, 搜索) get a large title via "
                "rootTabTitle(_:onScroll:); pushed pages and sheets use .inline",
        pattern=re.compile(r"\brootTabTitle\s*\("),
        include=SCAN_ROOTS,
        allowlist=TAB_ROOT_TITLE_FILES,
        debt=False,
    ),
    Check(
        id="title-display-mode",
        message="use .inline; tab roots use rootTabTitle(_:onScroll:)",
        pattern=re.compile(
            r"\b(?:navigationBar|toolbar)TitleDisplayMode\s*\([^)]*\.(?:large|automatic|inlineLarge)\b"),
        include=SCAN_ROOTS,
    ),
    Check(
        id="hardcoded-style",
        message="use DSColor / DSFont / DSSpacing design tokens instead of hardcoded colors and fonts",
        pattern=re.compile(
            r"\bColor\(\s*red\s*:|\bColor\(\s*\.sRGB|\bUIColor\(\s*red\s*:|\.font\(\s*\.system\(|\bFont\.system\("),
        include=("Modules/Features", "Modules/SharedUI"),
        exclude=("Modules/SharedUI/DesignSystem",),
    ),
    Check(
        id="silent-try",
        message="don't discard errors in pipelines with try?; propagate them or log via AppLogger",
        pattern=re.compile(r"\btry\?"),
        include=(
            "Modules/Core/BookSource",
            "Modules/Core/RuleEngine",
            "Modules/Services/Network",
            "Modules/Services/Online",
            "Modules/Services/RSS",
            "Modules/Services/OPDS",
        ),
    ),
    Check(
        id="silent-read",
        message="a failed read or decode is not an empty store: read a store's own file or "
                "UserDefaults value through StoredFile / StoredDefaults (only a missing one is "
                "empty), or do/catch and log through AppLogger",
        pattern=re.compile(
            r"\btry\?.*?(?:\.decode\(|\bData\(\s*contentsOf|\bString\(\s*contentsOf|contentsOfFile"
            r"|\bPropertyListSerialization\b|\bJSONSerialization\s*\.\s*jsonObject)"),
        include=SCAN_ROOTS,
    ),
    Check(
        id="timing-wait",
        message="await the real signal (async value, callback, notification) instead of a delay",
        pattern=re.compile(r"\bTask\s*\.\s*sleep\s*\(|\basyncAfter\s*\("),
        include=SCAN_ROOTS,
    ),
)
CHECK_IDS = frozenset(c.id for c in CHECKS)
DEBT_CHECKS = tuple(c for c in CHECKS if c.debt)

ALLOW_MARKER = re.compile(r"//\s*convention-allow:\s*([A-Za-z0-9_-]+)\s+\S")


@dataclass(frozen=True)
class Violation:
    check: Check
    path: str
    line: int

    def __str__(self) -> str:
        return f"{self.path}:{self.line}: [{self.check.id}] {self.check.message}"


Counts = Dict[str, Dict[str, int]]  # check id -> path -> count


def _under(path: str, directory: str) -> bool:
    return path == directory or path.startswith(directory + "/")


def code_part(line: str) -> str:
    """The line up to its `//` comment, if any: a `//` inside a "string" does not start one."""
    in_string = False
    i = 0
    n = len(line)
    while i < n:
        c = line[i]
        if in_string:
            if c == "\\":
                i += 2
                continue
            if c == '"':
                in_string = False
        elif c == '"':
            in_string = True
        elif c == "/" and line.startswith("//", i):
            return line[:i]
        i += 1
    return line


def is_allowed(lines: List[str], index: int, check_id: str) -> bool:
    for j in (index, index - 1):
        if j >= 0 and any(m.group(1) == check_id for m in ALLOW_MARKER.finditer(lines[j])):
            return True
    return False


def swift_files(root: str) -> Iterator[Tuple[str, str]]:
    for top in SCAN_ROOTS:
        base = os.path.join(root, top)
        if not os.path.isdir(base):
            continue
        for dirpath, dirnames, filenames in os.walk(base):
            dirnames[:] = sorted(d for d in dirnames if not d.startswith("."))
            for name in sorted(filenames):
                if name.endswith(".swift"):
                    full = os.path.join(dirpath, name)
                    yield os.path.relpath(full, root).replace(os.sep, "/"), full


def scan(root: str) -> List[Violation]:
    violations: List[Violation] = []
    for path, full in swift_files(root):
        checks = [c for c in CHECKS if c.applies_to(path)]
        if not checks:
            continue
        with open(full, encoding="utf-8", errors="replace") as f:
            text = f.read()
        checks = [c for c in checks if c.pattern.search(text)]
        if not checks:
            continue
        lines = [l.rstrip("\r") for l in text.split("\n")]
        for index, line in enumerate(lines):
            hits = [c for c in checks if c.pattern.search(line)]
            if not hits:
                continue
            code = code_part(line)
            for check in hits:
                if check.pattern.search(code) and not is_allowed(lines, index, check.id):
                    violations.append(Violation(check, path, index + 1))
    return violations


def count(violations: List[Violation]) -> Counts:
    counts: Counts = {c.id: defaultdict(int) for c in DEBT_CHECKS}
    for v in violations:
        if v.check.debt:
            counts[v.check.id][v.path] += 1
    return {k: dict(v) for k, v in counts.items()}


def load_baseline(path: str) -> Optional[Counts]:
    if not os.path.exists(path):
        return None
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    if not isinstance(data, dict) or not all(
        isinstance(files, dict) and all(isinstance(n, int) for n in files.values())
        for files in data.values()
    ):
        sys.exit(f"{BASELINE_RELPATH}: expected {{check-id: {{path: count}}}}")
    for key in data:
        if key not in CHECK_IDS or key == "tab-root-title":
            print(f"note: {BASELINE_RELPATH} has an entry for '{key}', which is not a debt-tracked "
                  "check; it is ignored and dropped on the next --update-baseline")
    return data


def write_baseline(path: str, counts: Counts) -> None:
    data = {cid: {p: n for p, n in sorted(files.items()) if n > 0} for cid, files in counts.items()}
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, sort_keys=True, ensure_ascii=False)
        f.write("\n")


def totals(counts: Counts) -> str:
    return ", ".join(f"{cid} {sum(counts.get(cid, {}).values())}" for cid in sorted(counts))


def print_violations(violations: List[Violation]) -> None:
    for v in sorted(violations, key=lambda v: (v.path, v.line, v.check.id)):
        print(v)


def over_baseline(counts: Counts, baseline: Counts) -> List[Tuple[str, str, int, int]]:
    """(check id, path, baseline count, current count) for every file over its baseline."""
    over = []
    for cid, files in counts.items():
        base = baseline.get(cid, {})
        for path, n in sorted(files.items()):
            if n > base.get(path, 0):
                over.append((cid, path, base.get(path, 0), n))
    return over


def run_check(violations: List[Violation], counts: Counts, baseline: Optional[Counts]) -> int:
    root_title = [v for v in violations if not v.check.debt]
    if baseline is None:
        print(f"note: no {BASELINE_RELPATH}; run with --update-baseline to create it")
        baseline = {}
    over = over_baseline(counts, baseline)
    over_keys = {(cid, path) for cid, path, _, _ in over}
    offending = root_title + [v for v in violations if (v.check.id, v.path) in over_keys]

    if offending:
        print_violations(offending)
        print()
        print(f"check_conventions: FAILED — {len(root_title)} tab-root-title violation(s), "
              f"{len(over)} file(s) over the debt baseline")
        for cid, path, b, n in over:
            print(f"  {path} [{cid}]: baseline {b}, now {n}")
        print("Fix the new violation(s), or exempt a justified line with "
              "`// convention-allow: <check-id> <reason>` on it or the line above.")
        return 1

    went_down = defaultdict(int)
    for cid, files in baseline.items():
        if cid not in counts:
            continue
        for path, b in files.items():
            n = counts[cid].get(path, 0)
            if n < b:
                went_down[cid] += b - n
    if went_down:
        detail = ", ".join(f"{cid} -{d}" for cid, d in sorted(went_down.items()))
        print(f"note: debt went down ({detail}); run `python3 scripts/check_conventions.py "
              "--update-baseline` to lock in the reduction")
    print(f"check_conventions: OK — debt: {totals(counts)}; tab-root-title clean")
    return 0


def run_update(violations: List[Violation], counts: Counts, baseline: Optional[Counts], path: str) -> int:
    if baseline is None:
        write_baseline(path, counts)
        print(f"created {BASELINE_RELPATH} — debt: {totals(counts)}")
    else:
        seeded = [cid for cid in counts if cid not in baseline]
        known = {cid: baseline[cid] for cid in counts if cid in baseline}
        over = over_baseline({cid: counts[cid] for cid in known}, known)
        if over:
            over_keys = {(cid, p) for cid, p, _, _ in over}
            print_violations([v for v in violations if (v.check.id, v.path) in over_keys])
            print()
            print("refused: debt only goes down, and these files have more violations than the baseline:")
            for cid, p, b, n in over:
                print(f"  {p} [{cid}]: baseline {b}, now {n}")
            print("Fix them, or exempt a justified line with `// convention-allow: <check-id> <reason>`.")
            return 1
        before = {cid: sum(baseline.get(cid, {}).values()) for cid in counts}
        write_baseline(path, counts)
        changes = [f"{cid} {before[cid]} -> {sum(counts[cid].values())}" for cid in sorted(counts)
                   if cid not in seeded and before[cid] != sum(counts[cid].values())]
        for cid in seeded:
            print(f"note: '{cid}' was not in the baseline; seeded it from current counts")
        print(f"updated {BASELINE_RELPATH}" + (f" — {', '.join(changes)}" if changes else " — no count changed")
              + f"; debt: {totals(counts)}")

    root_title = [v for v in violations if not v.check.debt]
    if root_title:
        print_violations(root_title)
        print(f"check_conventions: FAILED — {len(root_title)} tab-root-title violation(s) (not baselined)")
        return 1
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        prog="scripts/check_conventions.py",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--list", action="store_true", help="print every current violation, baselined ones too")
    mode.add_argument("--update-baseline", action="store_true",
                      help="rewrite the baseline from current counts; refused if any count would go up")
    # For testing the script itself: scan a copy of the tree (with its own scripts/ baseline).
    parser.add_argument("--root", default=REPO_ROOT, help=argparse.SUPPRESS)
    args = parser.parse_args()

    root = os.path.abspath(args.root)
    baseline_path = os.path.join(root, BASELINE_RELPATH)
    violations = scan(root)
    counts = count(violations)

    if args.list:
        print_violations(violations)
        root_title = sum(1 for v in violations if not v.check.debt)
        print(f"check_conventions: {len(violations)} violation(s) — debt: {totals(counts)}; "
              f"tab-root-title {root_title}")
        return 0
    baseline = load_baseline(baseline_path)
    if args.update_baseline:
        return run_update(violations, counts, baseline, baseline_path)
    return run_check(violations, counts, baseline)


if __name__ == "__main__":
    sys.exit(main())
