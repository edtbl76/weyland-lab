"""Tests for scripts/lib/sealing-key-restore-rehearsal/verdict.py (B273 / EMA-380, 2026-12-21).

The sealing-key restore rehearsal loads the keys from the newest rogueone backup into a throwaway controller, applies
every SealedSecret committed in git, and asks verdict.py whether each one came back as a Secret. The decisions pinned
here: a SealedSecret counts only when the controller reports it Synced AND its Secret exists with every key the
sealed copy encrypts; a missing, unsynced or short Secret names the object (never a value); fewer SealedSecrets than
git commits is a failure, not a smaller pass; and an empty or unreadable input is no verdict at all (exit 2).
Input shapes are copied from the live controller 0.38.4 (`kubectl get sealedsecrets -A -o json`, 2026-12-21); the
Secrets come in as `<namespace>/<name> <key>,<key>,` lines (a go-template that never reads a value).
"""
import json
import os
import subprocess
import sys

import pytest

LIB = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "lib", "sealing-key-restore-rehearsal")
VERDICT = os.path.join(LIB, "verdict.py")


def _sealed(ns, name, keys, synced=True, message=""):
    cond = {"type": "Synced", "status": "True" if synced else "False"}
    if message:
        cond["message"] = message
    return {
        "metadata": {"namespace": ns, "name": name},
        "spec": {"encryptedData": {k: "AgB-ciphertext" for k in keys}},
        "status": {"conditions": [cond]},
    }


def _run(tmp_path, sealed_items, secret_lines, expected):
    s = tmp_path / "sealed.json"
    s.write_text(json.dumps({"items": sealed_items}) if sealed_items is not None else "")
    k = tmp_path / "secrets.txt"
    k.write_text("".join(line + "\n" for line in secret_lines))
    p = subprocess.run([sys.executable, VERDICT, str(s), str(k), str(expected)], capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr


def test_every_sealed_secret_decrypted_is_ok(tmp_path):
    rc, out = _run(
        tmp_path,
        [_sealed("weyland", "a", ["x", "y"]), _sealed("n8n", "b", ["k"])],
        ["weyland/a x,y,", "n8n/b k,", "kube-system/unrelated z,"],
        2,
    )
    assert rc == 0, out
    assert "verdict: OK sealed=2 decrypted=2" in out


def test_a_sealed_secret_the_controller_could_not_decrypt_fails_and_is_named(tmp_path):
    rc, out = _run(
        tmp_path,
        [_sealed("weyland", "a", ["x"]), _sealed("n8n", "b", ["k"], synced=False, message="no key could decrypt secret")],
        ["weyland/a x,"],
        2,
    )
    assert rc == 1, out
    assert "n8n/b" in out and "not synced" in out and "no key could decrypt secret" in out
    assert "verdict: FAIL sealed=2 decrypted=1" in out


def test_synced_but_no_secret_fails(tmp_path):
    rc, out = _run(tmp_path, [_sealed("weyland", "a", ["x"])], [], 1)
    assert rc == 1, out
    assert "weyland/a" in out and "no Secret" in out


def test_a_secret_missing_an_encrypted_key_fails_and_names_the_key_not_a_value(tmp_path):
    rc, out = _run(tmp_path, [_sealed("weyland", "a", ["x", "y"])], ["weyland/a x,"], 1)
    assert rc == 1, out
    assert "weyland/a" in out and "missing key(s) y" in out
    assert "AgB-ciphertext" not in out


def test_fewer_sealed_secrets_than_git_commits_is_a_failure(tmp_path):
    rc, out = _run(tmp_path, [_sealed("weyland", "a", ["x"])], ["weyland/a x,"], 3)
    assert rc == 1, out
    assert "1 SealedSecret(s) in the cluster, 3 committed in git" in out


def test_no_sealed_secrets_is_no_verdict(tmp_path):
    rc, out = _run(tmp_path, [], [], 0)
    assert rc == 2, out
    assert "NOT A PASS" in out


def test_unreadable_sealed_list_is_no_verdict(tmp_path):
    rc, out = _run(tmp_path, None, [], 1)
    assert rc == 2, out
    assert "NOT A PASS" in out


@pytest.mark.parametrize("args", [[], ["a"], ["a", "b", "not-a-number"]])
def test_bad_arguments_are_no_verdict(tmp_path, args):
    p = subprocess.run([sys.executable, VERDICT, *args], capture_output=True, text=True)
    assert p.returncode == 2
    assert "usage:" in p.stdout + p.stderr
