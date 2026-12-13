"""Tests for scripts/lib/sqlite-restore-rehearsal/restore_copy.py (B273 / EMA-380, 2026-12-12).

restore_copy.py is the rehearsal pod's init step: it picks the backup to restore and lays it out as the app's data dir. The
decisions: only a COMPLETE backup counts (sqlite_backup.py writes manifest.json last, and an `.inprogress-` dir is an
interrupted run), the newest complete one wins, archives are unpacked beside the database, and --break (BREAK=<table>)
restores the backup with that one table emptied. A missing backup is a loud failure (exit 1, `NO BACKUP:`), never an empty data dir.
"""
import io
import json
import os
import sqlite3
import sys
import tarfile

LIB = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "lib", "sqlite-restore-rehearsal")
sys.path.insert(0, LIB)

import restore_copy as rc  # noqa: E402 - not "copy.py": that would shadow the stdlib module for every later test


def _backup(root, ts, *, manifest=True, rows=1, archive=None):
    d = root / ts
    d.mkdir(parents=True)
    con = sqlite3.connect(d / "app.db")
    con.execute("create table users (id integer)")
    con.executemany("insert into users values (?)", [(i,) for i in range(rows)])
    con.commit()
    con.close()
    if archive:
        src = root / f"src-{ts}" / archive
        src.mkdir(parents=True)
        (src / "f.txt").write_text("x")
        with tarfile.open(d / f"{archive}.tar.gz", "w:gz") as tf:
            tf.add(src, arcname=archive)
    if manifest:
        (d / "manifest.json").write_text(json.dumps({"counts": {"users": rows}}))
    return d


def _run(root, dest, brk=""):
    out = io.StringIO()
    code = rc.main([str(root), str(dest), "app.db", f"{os.getuid()}:{os.getgid()}"], env={"BREAK": brk}, stdout=out)
    return code, out.getvalue()


def _rows(path):
    con = sqlite3.connect(path)
    try:
        return con.execute("select count(*) from users").fetchone()[0]
    finally:
        con.close()


def test_the_newest_complete_backup_is_copied(tmp_path):
    root, dest = tmp_path / "b", tmp_path / "d"
    dest.mkdir()
    _backup(root, "20261211T045000Z", rows=1)
    _backup(root, "20261212T045000Z", rows=3)
    code, out = _run(root, dest)
    assert code == 0
    assert out.startswith("backup: 20261212T045000Z ")
    assert '"users": 3' in out
    assert _rows(dest / "app.db") == 3


def test_a_backup_without_its_manifest_is_skipped(tmp_path):
    root, dest = tmp_path / "b", tmp_path / "d"
    dest.mkdir()
    _backup(root, "20261211T045000Z", rows=1)
    _backup(root, "20261212T045000Z", rows=3, manifest=False)  # interrupted: manifest.json is written last
    code, out = _run(root, dest)
    assert code == 0
    assert out.startswith("backup: 20261211T045000Z ")


def test_an_inprogress_dir_is_never_chosen(tmp_path):
    root, dest = tmp_path / "b", tmp_path / "d"
    dest.mkdir()
    _backup(root, "20261211T045000Z")
    _backup(root, ".inprogress-20261213T045000Z")
    _, out = _run(root, dest)
    assert out.startswith("backup: 20261211T045000Z ")


def test_archives_are_unpacked_beside_the_database(tmp_path):
    root, dest = tmp_path / "b", tmp_path / "d"
    dest.mkdir()
    _backup(root, "20261212T045000Z", archive="uploads")
    code, _ = _run(root, dest)
    assert code == 0
    assert (dest / "uploads" / "f.txt").read_text() == "x"


def test_no_complete_backup_is_a_loud_failure(tmp_path):
    root, dest = tmp_path / "b", tmp_path / "d"
    dest.mkdir()
    _backup(root, "20261212T045000Z", manifest=False)
    code, out = _run(root, dest)
    assert code == 1
    assert out.startswith("NO BACKUP:")
    assert not (dest / "app.db").exists()


def test_break_restores_the_backup_with_one_table_emptied(tmp_path):
    # the app must START on the broken copy (an empty file stops Bifrost before its API answers: no pricing data
    # offline), so the fail-closed proof exercises the comparison, not the start-up
    root, dest = tmp_path / "b", tmp_path / "d"
    dest.mkdir()
    _backup(root, "20261212T045000Z", rows=3)
    code, out = _run(root, dest, brk="users")
    assert code == 0
    assert out.startswith("backup: 20261212T045000Z ")
    assert "--break: emptied users" in out
    assert _rows(dest / "app.db") == 0


def test_break_naming_a_table_that_does_not_exist_is_a_loud_failure(tmp_path):
    root, dest = tmp_path / "b", tmp_path / "d"
    dest.mkdir()
    _backup(root, "20261212T045000Z", rows=3)
    code, out = _run(root, dest, brk="nope")
    assert code == 1
    assert "NO BACKUP:" in out or "BREAK FAILED:" in out
