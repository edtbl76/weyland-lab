"""The SQLite restore rehearsal's init step: lay out the newest COMPLETE backup as the app's data dir (B273, 2026-12-12).

    restore_copy.py <backup-root> <data-dir> <db-file> <uid:gid>     env BREAK=<table>: then empty that one table

scripts/sqlite_backup.py writes <backup-root>/<UTC timestamp>/ and writes manifest.json LAST, renaming an
`.inprogress-<ts>` dir only once complete. So a backup counts only with its manifest and database present; the newest
such dir is copied (the database, plus every <dir>.tar.gz archive unpacked beside it) and handed to uid:gid. Prints
`backup: <ts> counts=<manifest counts>`, or `NO BACKUP: <why>` and exit 1: a missing backup is never an empty data dir.
BREAK=<table> is the rehearsal's fail-closed proof: the real backup with one key table emptied, so the app still STARTS
(an empty file does not: Bifrost cannot start offline without the pricing data in its database) and the check itself
has to catch the missing state.
Standard library only (it runs in the backup CronJobs' python image).
"""

import json
import os
import shutil
import sqlite3
import sys
import tarfile

MANIFEST = "manifest.json"


def _newest_complete(root: str, db: str) -> str | None:
    if not os.path.isdir(root):
        return None
    names = sorted((n for n in os.listdir(root) if not n.startswith(".")), reverse=True)
    for name in names:
        d = os.path.join(root, name)
        if os.path.isfile(os.path.join(d, MANIFEST)) and os.path.isfile(os.path.join(d, db)):
            return name
    return None


def _chown_tree(path: str, uid: int, gid: int) -> None:
    os.chown(path, uid, gid)
    for base, dirs, files in os.walk(path):
        for n in dirs + files:
            os.chown(os.path.join(base, n), uid, gid)


def main(argv=None, env=None, stdout=sys.stdout) -> int:
    argv = sys.argv[1:] if argv is None else argv
    env = os.environ if env is None else env
    if len(argv) != 4:
        print(__doc__.splitlines()[2].strip(), file=sys.stderr)
        return 2
    root, dest, db, owner = argv
    uid, gid = (int(x) for x in owner.split(":"))

    ts = _newest_complete(root, db)
    if ts is None:
        print(f"NO BACKUP: no directory with {MANIFEST} and {db} under {root}", file=stdout, flush=True)
        return 1
    src = os.path.join(root, ts)
    shutil.copy2(os.path.join(src, db), os.path.join(dest, db))
    for name in sorted(os.listdir(src)):
        if name.endswith(".tar.gz"):
            with tarfile.open(os.path.join(src, name)) as tf:
                tf.extractall(dest, filter="data")
    with open(os.path.join(src, MANIFEST), encoding="utf-8") as fh:
        counts = json.load(fh).get("counts", {})
    note = ""
    table = env.get("BREAK", "")
    if table:
        try:
            _empty_table(os.path.join(dest, db), table)
        except sqlite3.Error as exc:
            print(f"BREAK FAILED: {table}: {exc}", file=stdout, flush=True)
            return 1
        note = f" --break: emptied {table}"
    _chown_tree(dest, uid, gid)  # last, so nothing SQLite wrote while breaking is left root-owned
    print(f"backup: {ts} counts={json.dumps(counts, sort_keys=True)}{note}", file=stdout, flush=True)
    return 0


def _empty_table(path: str, table: str) -> None:
    con = sqlite3.connect(path)
    try:
        known = {r[0] for r in con.execute("select name from sqlite_master where type = 'table'")}
        if table not in known:
            raise sqlite3.OperationalError(f"no such table {table}")
        con.execute(f'delete from "{table}"')  # the name was just checked against sqlite_master
        con.commit()
    finally:
        con.close()


if __name__ == "__main__":
    sys.exit(main())
