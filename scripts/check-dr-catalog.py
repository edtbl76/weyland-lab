#!/usr/bin/env python3
"""Every docs/dr.md catalog row says whether its APPLICATION restores, not only its data (B273, 2026-12-11).

Before B273 every restore test in the catalog compared data (row counts, hashes, an integrity check) and none started
the application on restored state, so encrypted credentials and state split across two stores were never proven (B161:
Dify's database restored, its key bucket restored, nobody showed the pair decrypts). The catalog's
`App-level restore` column records that proof for each row, and this guard keeps it filled. Each cell must start with:

    a date            **2026-12-11** — REHEARSAL OK ...   (bold optional)
    N/A — <reason>    why no application-level restore applies
    GAP (EMA-###)     not yet proven, tied to the issue that will prove it (bold optional)

    python3 scripts/check-dr-catalog.py              # repo-guards
    python3 scripts/check-dr-catalog.py --no-gaps    # B273 close-out: no GAP may remain

Exit 0 valid · 1 a defect, named by row · 2 could not run (no file, no Catalog table, no column or no rows).
DR_DOC overrides the path (tests). Runbook: docs/dr.md § Catalog.
"""
import os
import re
import sys

COLUMN = "App-level restore"
DATED = re.compile(r"^(\*\*)?\d{4}-\d{2}-\d{2}\b")
NA = re.compile(r"^(\*\*)?N/A(\*\*)?")
GAP = re.compile(r"^(\*\*)?GAP(\*\*)?\b")
ISSUE = re.compile(r"\bEMA-\d+\b")
# A cell boundary is a pipe that is not escaped (`\|` is a literal pipe inside a cell).
CELL_SPLIT = re.compile(r"(?<!\\)\|")


def _cells(line: str) -> list:
    return [c.strip() for c in CELL_SPLIT.split(line.strip())[1:-1]]


def _catalog(text: str):
    """The header and data rows of the table under `## Catalog`, or None when there is no such table."""
    lines = text.split("\n")
    try:
        start = lines.index("## Catalog")
    except ValueError:
        return None
    table = []
    for line in lines[start + 1:]:
        if line.startswith("## "):
            break
        if line.startswith("|"):
            table.append(line)
        elif table:
            break
    if len(table) < 2:
        return None
    return _cells(table[0]), table[2:]


def _check_value(value: str, no_gaps: bool):
    """The defect in one App-level restore cell, or None."""
    if not value:
        return "App-level restore is empty"
    if DATED.match(value):
        return None
    na = NA.match(value)
    if na:
        reason = value[na.end():].strip().lstrip("—-").strip()
        return None if reason else "N/A needs a reason (`N/A — <why>`)"
    gap = GAP.match(value)
    if gap:
        if not ISSUE.search(value[gap.end():]):
            return "GAP needs an issue id (`GAP (EMA-###)`)"
        return "still a GAP (--no-gaps)" if no_gaps else None
    return "must start with a date, `N/A — <reason>` or `GAP (EMA-###)`"


def _load(path: str):
    """(header, rows) of the catalog, or (None, reason) when the guard cannot run."""
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
    except OSError as exc:
        return None, f"cannot read {path}: {exc}"
    parsed = _catalog(text)
    if parsed is None:
        return None, f"no '## Catalog' table in {path}"
    header, rows = parsed
    if COLUMN not in header:
        return None, f"no '{COLUMN}' column in the Catalog table (header: {header})"
    if not rows:
        return None, "the Catalog table has no rows"
    return (header, rows), None


def _check_rows(header: list, rows: list, no_gaps: bool):
    """(defects, gap count) over every catalog row."""
    col = header.index(COLUMN)
    defects, gaps = [], 0
    for row in rows:
        cells = _cells(row)
        name = cells[0] if cells else row[:40]
        if len(cells) != len(header):
            defects.append(f"{name}: {len(cells)} cells, expected {len(header)}")
            continue
        value = cells[col]
        gaps += bool(GAP.match(value))
        problem = _check_value(value, no_gaps)
        if problem:
            defects.append(f"{name}: {problem}")
    return defects, gaps


def main(argv: list) -> int:
    no_gaps = "--no-gaps" in argv
    path = os.environ.get("DR_DOC") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "docs", "dr.md")
    table, reason = _load(path)
    if table is None:
        print(f"check-dr-catalog: {reason}")
        return 2
    header, rows = table
    defects, gaps = _check_rows(header, rows, no_gaps)
    if defects:
        print(f"check-dr-catalog: FAIL {len(defects)} row(s)")
        for d in defects:
            print(f"  {d}")
        return 1
    print(f"check-dr-catalog: OK rows={len(rows)} gaps={gaps}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
