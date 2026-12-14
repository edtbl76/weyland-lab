#!/usr/bin/env python3
"""B273 (EMA-380, 2026-12-14): manifests and verdicts for scripts/minio-restore-rehearsal.sh.

  bucket_facts.py manifest <aidlc-kb|ai-sessions>
      Read the bucket with its REAL consumer, the Dagster asset's own reader (`_read_minio_docs`,
      `_read_minio_sessions`; MINIO_* environment as the asset uses it), and print a manifest: a header
      `manifest: <bucket> items=N`, then `key<TAB>sha<TAB>stamp` per item, sorted. Hashes only: no content leaves.
      Run twice: in the rehearsal pod against the backup copy, and in the live user-code pod against live MinIO.
  bucket_facts.py compare <bucket> <restored-manifest> <live-manifest>
      The verdict (on rogueone). tofu-state manifests come from tofu_facts.sh, one line per stack.

Fail closed: an absent live manifest, or a header whose count disagrees with its lines, is no verdict (exit 2); a copy
the consumer could not read is a FAIL (exit 1), never a skip.
EXIT: 0 REHEARSAL OK · 1 REHEARSAL FAIL · 2 no verdict
"""
from __future__ import annotations

import hashlib
import json
import logging
import sys

STATIC = {"aidlc-kb"}  # written on demand, never since the copy: every item must match live exactly
OK, FAIL, NO_VERDICT = 0, 1, 2


def sha(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()[:16]


def _read_kb() -> list:
    from weyland_pipeline.assets.aidlc_kb import _read_minio_docs  # the live image's own reader
    return _read_minio_docs(logging.getLogger("rehearsal"))


def _read_sessions() -> list:
    from weyland_pipeline.assets.ai_session import _read_minio_sessions
    return _read_minio_sessions(logging.getLogger("rehearsal"))


def _kb_row(doc: dict) -> tuple:
    return doc["source_path"], sha(doc["content"]), ""


def _session_row(summary: dict) -> tuple:
    if not summary.get("session_id"):
        raise ValueError("a session summary has no session_id")
    return summary["session_id"], sha(json.dumps(summary, sort_keys=True)), str(summary.get("ended_at") or "")


READERS = {"aidlc-kb": _read_kb, "ai-sessions": _read_sessions}
ROWS = {"aidlc-kb": _kb_row, "ai-sessions": _session_row}


def manifest(bucket: str, stdout, readers=None) -> int:
    # any failure to read is reported as an error manifest, never as an empty one
    try:
        rows = sorted(ROWS[bucket](item) for item in (readers or READERS)[bucket]())
    except Exception as exc:  # noqa: BLE001
        print(f"manifest: error={type(exc).__name__}:{(str(exc).splitlines() or [''])[0][:120]}", file=stdout)
        return NO_VERDICT
    print(f"manifest: {bucket} items={len(rows)}", file=stdout)
    for row in rows:
        print("\t".join(row), file=stdout)
    return OK


class NoVerdict(Exception):
    pass


def _read(path: str, side: str) -> tuple[str | None, list]:
    """(error, rows) of one manifest. A missing/empty file or a truncated one is NoVerdict."""
    try:
        with open(path, encoding="utf-8") as fh:
            lines = [ln.rstrip("\n") for ln in fh if ln.strip()]
    except OSError as exc:
        raise NoVerdict(f"{side} manifest unreadable ({exc})") from None
    if not lines or not lines[0].startswith("manifest: "):
        raise NoVerdict(f"{side} returned no manifest")
    head = lines[0][len("manifest: "):]
    if head.startswith("error="):
        return head[len("error="):], []
    try:
        count = int(head.rsplit("items=", 1)[1])
    except (IndexError, ValueError):
        raise NoVerdict(f"{side} manifest header is unreadable: {lines[0]}") from None
    rows = [ln.split("\t") for ln in lines[1:]]
    if len(rows) != count:
        raise NoVerdict(f"{side} manifest is truncated ({len(rows)} lines, header says {count})")
    return None, rows


def _grew(copy_row: list, live_row: list) -> bool:
    """A session summary is rewritten while its session runs: a later ended_at on live is growth, not damage."""
    copy_end = copy_row[2] if len(copy_row) > 2 else ""
    live_end = live_row[2] if len(live_row) > 2 else ""
    return bool(copy_end) and live_end > copy_end


def _classify(bucket: str, c: dict, lv: dict) -> tuple[list, list, list]:
    """(matched, grown, differ) keys of the copy, every one of which live holds."""
    matched, grown, differ = [], [], []
    for key in sorted(c):
        if c[key][1] == lv[key][1]:
            matched.append(key)
        elif bucket not in STATIC and _grew(c[key], lv[key]):
            grown.append(key)
        else:
            differ.append(key)
    return matched, grown, differ


def _objects(bucket: str, copy: list, live: list) -> tuple[int, str]:
    c = {r[0]: r for r in copy}
    lv = {r[0]: r for r in live}
    if not c:
        return FAIL, f"REHEARSAL FAIL facts: the copy holds 0 of live's {len(lv)} items"
    absent = sorted(k for k in c if k not in lv)
    if absent:
        return FAIL, f"REHEARSAL FAIL facts: {len(absent)} of {len(c)} copied items are not in live (first: {absent[0]})"
    matched, grown, differ = _classify(bucket, c, lv)
    if differ:
        return FAIL, f"REHEARSAL FAIL facts: {len(differ)} of {len(c)} items differ from live (first: {differ[0]})"
    added = sorted(k for k in lv if k not in c)
    if bucket not in STATIC:
        return OK, (f"REHEARSAL OK bucket={bucket} items={len(c)} matched={len(matched)} grown_since={len(grown)} "
                    f"added_since={len(added)}")
    if added:
        return FAIL, f"REHEARSAL FAIL facts: live has {len(added)} items the copy lacks (first: {added[0]})"
    return OK, f"REHEARSAL OK bucket={bucket} items={len(c)} matched={len(matched)}"


def _tofu_stack(row: list, live: dict) -> tuple[str | None, bool]:
    """(FAIL line or None, whether the stack matched live at the same serial) for one stack of the copy."""
    stack = row[0]
    if len(row) > 1 and row[1] == "ERROR":
        return f"REHEARSAL FAIL read: tofu could not list {stack} from the copy ({row[2] if len(row) > 2 else ''})", False
    _, lineage, serial, count, digest = row
    if int(count) == 0:
        return f"REHEARSAL FAIL facts: {stack} holds no resources", False
    other = live.get(stack)
    if not other or other[1] == "ERROR":
        raise NoVerdict(f"live tofu could not list {stack}")
    if other[1] != lineage:
        return f"REHEARSAL FAIL facts: {stack} is another state (lineage differs from live)", False
    if int(serial) > int(other[2]):
        return f"REHEARSAL FAIL facts: {stack} copy serial {serial} is newer than live's {other[2]}", False
    if int(serial) < int(other[2]):
        return None, False  # live applied since the copy was taken: its resources may differ
    if other[4] != digest:
        return f"REHEARSAL FAIL facts: {stack} at serial {serial} lists other resources than live", False
    return None, True


def _tofu(copy: list, live: list) -> tuple[int, str]:
    by_stack = {r[0]: r for r in live}
    matched, applied, resources = 0, [], 0
    for row in copy:
        failed, same = _tofu_stack(row, by_stack)
        if failed:
            return FAIL, failed
        matched += same
        if not same:
            applied.append(row[0])
        resources += int(row[3])
    out = f"REHEARSAL OK bucket=tofu-state items={len(copy)} matched={matched} resources={resources}"
    return OK, out + (f" applied_since={','.join(applied)}" if applied else "")


def compare(bucket: str, restored: str, live: str) -> tuple[int, str]:
    try:
        live_err, live_rows = _read(live, "live")
        if live_err:
            raise NoVerdict(f"live could not be read ({live_err})")
        if not live_rows:
            raise NoVerdict("live holds no items: a match on zero proves nothing")
        copy_err, copy_rows = _read(restored, "the copy")
        if copy_err:
            return FAIL, f"REHEARSAL FAIL read: the consumer could not read the copy ({copy_err})"
        if bucket == "tofu-state":
            if not copy_rows:
                return FAIL, f"REHEARSAL FAIL facts: the copy holds 0 of live's {len(live_rows)} items"
            return _tofu(copy_rows, live_rows)
        return _objects(bucket, copy_rows, live_rows)
    except NoVerdict as exc:
        return NO_VERDICT, f"NOT A PASS: {exc}"


def main(argv: list[str], stdout=sys.stdout, readers=None) -> int:
    if len(argv) == 2 and argv[0] == "manifest" and argv[1] in READERS:
        return manifest(argv[1], stdout, readers)
    if len(argv) == 4 and argv[0] == "compare":
        code, line = compare(argv[1], argv[2], argv[3])
        print(line, file=stdout)
        return code
    print("usage: bucket_facts.py manifest <aidlc-kb|ai-sessions> | compare <bucket> <restored> <live>",
          file=sys.stderr)
    return NO_VERDICT


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
