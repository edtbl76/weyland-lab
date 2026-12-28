"""Tests for check_odcs_breaking.py: the CI gate that fails a contract change that breaks its consumers (B274).

CI here runs on `main` after a push (manual and cron pipelines, no PR event), so there is no "the PR's base" to diff
against. The gate walks each contract's own git history instead: every consecutive pair of versions inside the
contract's current MAJOR version must be non-breaking (datacontract-cli `breaking`). A new major version is the one
sanctioned way to break, and starts a fresh baseline.

git and datacontract-cli are injected, so these tests assert the gate's DECISIONS. The `breaking` output parsed in the
last group is the JSON datacontract-cli 1.2.12 actually printed on 2026-12-28 (trimmed), not an assumed shape.
"""
import json
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))  # scripts/ on path

import check_odcs_breaking as b


def _contract(version, cols=("a",)):
    props = "".join(f"      - name: {c}\n        logicalType: string\n" for c in cols)
    return f"apiVersion: v3.1.0\nkind: DataContract\nid: x\nversion: {version}\nschema:\n  - name: t\n    properties:\n{props}"


class FakeGit:
    """A contract's history: newest first, each (sha, path-at-that-commit, text or None if deleted there)."""

    def __init__(self, commits, worktree=None, shallow=False):
        self.commits, self.worktree, self.shallow = commits, worktree, shallow

    def log_follow(self, path):
        return [(sha, p) for sha, p, _ in self.commits]

    def show(self, sha, path):
        for s, p, text in self.commits:
            if s == sha and p == path:
                if text is None:
                    raise b.GitError("deleted")
                return text
        raise b.GitError("no such object")

    def read_worktree(self, path):
        return self.worktree

    def is_shallow(self):
        return self.shallow


def _breaking_flags(*flagged_pairs):
    """A fake `breaking`: errors for the (old_version, new_version) pairs named, nothing otherwise. Records calls."""
    calls = []

    def breaking(old, new):
        ov, nv = b._fmt(b.version_of(old)), b._fmt(b.version_of(new))
        calls.append((ov, nv))
        return [{"path": "schema.t.properties.a", "message": "Removed property a"}] if (ov, nv) in flagged_pairs else []
    breaking.calls = calls
    return breaking


# ── the version chain ────────────────────────────────────────────────────────────────────────────────
def test_a_contract_with_one_version_is_new_and_passes_saying_so():
    git = FakeGit([("c1", "f.yaml", _contract("2.0.0"))], worktree=_contract("2.0.0"))
    r = b.check_contract("f.yaml", git, _breaking_flags())
    assert r.ok and "no previous version" in r.message


def test_a_breaking_change_inside_one_major_fails_and_names_what_broke():
    git = FakeGit([("c2", "f.yaml", _contract("2.1.0", ())), ("c1", "f.yaml", _contract("2.0.0"))],
                  worktree=_contract("2.1.0", ()))
    r = b.check_contract("f.yaml", git, _breaking_flags(("2.0.0", "2.1.0")))
    assert not r.ok
    assert "2.0.0 -> 2.1.0" in r.message and "Removed property a" in r.message and "bump the major" in r.message


def test_a_compatible_change_passes():
    git = FakeGit([("c2", "f.yaml", _contract("2.1.0", ("a", "b"))), ("c1", "f.yaml", _contract("2.0.0"))],
                  worktree=_contract("2.1.0", ("a", "b")))
    brk = _breaking_flags()
    assert b.check_contract("f.yaml", git, brk).ok
    assert brk.calls == [("2.0.0", "2.1.0")]                       # old first, new second


def test_every_step_inside_the_major_is_checked_not_only_the_newest_pair():
    # 2.0.0 -> 2.1.0 breaks; 2.1.0 -> 2.2.0 does not. Checking only the newest pair would miss it.
    git = FakeGit([("c3", "f.yaml", _contract("2.2.0")), ("c2", "f.yaml", _contract("2.1.0")),
                   ("c1", "f.yaml", _contract("2.0.0"))], worktree=_contract("2.2.0"))
    brk = _breaking_flags(("2.0.0", "2.1.0"))
    assert not b.check_contract("f.yaml", git, brk).ok
    assert set(brk.calls) == {("2.0.0", "2.1.0"), ("2.1.0", "2.2.0")}


def test_a_major_bump_starts_a_fresh_baseline():
    git = FakeGit([("c3", "f.yaml", _contract("3.0.0", ())), ("c2", "f.yaml", _contract("2.1.0")),
                   ("c1", "f.yaml", _contract("2.0.0"))], worktree=_contract("3.0.0", ()))
    brk = _breaking_flags(("2.1.0", "3.0.0"))
    r = b.check_contract("f.yaml", git, brk)
    assert r.ok and "no previous version within major 3" in r.message
    assert brk.calls == []                                          # the older major is never diffed


def test_a_version_that_goes_backwards_across_majors_fails():
    git = FakeGit([("c2", "f.yaml", _contract("1.5.0")), ("c1", "f.yaml", _contract("2.0.0"))],
                  worktree=_contract("1.5.0"))
    r = b.check_contract("f.yaml", git, _breaking_flags())
    assert not r.ok and "went backwards" in r.message


def test_an_uncommitted_edit_is_checked_as_the_newest_version():
    git = FakeGit([("c1", "f.yaml", _contract("2.0.0"))], worktree=_contract("2.0.1", ()))
    brk = _breaking_flags(("2.0.0", "2.0.1"))
    r = b.check_contract("f.yaml", git, brk)
    assert not r.ok and "working tree" in r.message


def test_a_renamed_contract_is_followed_through_its_old_path():
    git = FakeGit([("c2", "new.yaml", _contract("2.1.0")), ("c1", "old.yaml", _contract("2.0.0"))],
                  worktree=_contract("2.1.0"))
    brk = _breaking_flags()
    assert b.check_contract("new.yaml", git, brk).ok
    assert brk.calls == [("2.0.0", "2.1.0")]


def test_history_stops_at_a_commit_that_deleted_the_file():
    git = FakeGit([("c3", "f.yaml", _contract("2.1.0")), ("c2", "f.yaml", None), ("c1", "f.yaml", _contract("2.0.0"))],
                  worktree=_contract("2.1.0"))
    r = b.check_contract("f.yaml", git, _breaking_flags(("2.0.0", "2.1.0")))
    assert r.ok and "no previous version" in r.message


def test_identical_versions_are_not_diffed():
    git = FakeGit([("c2", "f.yaml", _contract("2.0.0")), ("c1", "f.yaml", _contract("2.0.0"))],
                  worktree=_contract("2.0.0"))
    brk = _breaking_flags()
    assert b.check_contract("f.yaml", git, brk).ok and brk.calls == []


def test_a_contract_without_a_semver_version_fails():
    git = FakeGit([("c1", "f.yaml", _contract("two"))], worktree=_contract("two"))
    r = b.check_contract("f.yaml", git, _breaking_flags())
    assert not r.ok and "semver" in r.message


# ── main: exit codes ─────────────────────────────────────────────────────────────────────────────────
def _main(tmp_path, git, breaking, lint=lambda p: (True, "")):
    (tmp_path / "d").mkdir(exist_ok=True)
    (tmp_path / "d" / "f.odcs.yaml").write_text(_contract("2.0.0"))
    return b.main(["--root", str(tmp_path)], git=git, breaking=breaking, lint=lint)


def test_main_passes_when_every_contract_passes(tmp_path, capsys):
    git = FakeGit([("c1", "f", _contract("2.0.0"))], worktree=_contract("2.0.0"))
    assert _main(tmp_path, git, _breaking_flags()) == 0
    assert "OK" in capsys.readouterr().out


def test_main_fails_1_on_a_lint_failure(tmp_path):
    git = FakeGit([("c1", "f", _contract("2.0.0"))], worktree=_contract("2.0.0"))
    assert _main(tmp_path, git, _breaking_flags(), lint=lambda p: (False, "quality was unexpected")) == 1


def test_main_fails_closed_2_when_the_tool_errors(tmp_path, capsys):
    git = FakeGit([("c2", "f", _contract("2.1.0")), ("c1", "f", _contract("2.0.0"))], worktree=_contract("2.1.0"))

    def broken(old, new):
        raise b.ToolError("datacontract printed no JSON")
    assert _main(tmp_path, git, broken) == 2
    assert "datacontract printed no JSON" in capsys.readouterr().err


def test_main_fails_closed_2_on_a_shallow_clone(tmp_path, capsys):
    git = FakeGit([], shallow=True)
    assert _main(tmp_path, git, _breaking_flags()) == 2
    assert "shallow" in capsys.readouterr().err


def test_main_fails_closed_2_when_there_are_no_contracts(tmp_path):
    assert b.main(["--root", str(tmp_path)], git=FakeGit([]), breaking=_breaking_flags(),
                  lint=lambda p: (True, "")) == 2


# ── parse_breaking: the real datacontract-cli 1.2.12 output ──────────────────────────────────────────
_REMOVED = {"v1": "old.yaml", "v2": "new.yaml", "perspective": "consumer", "summary": [], "entries": [
    {"path": "schema.price_daily.properties.volume", "change_type": "removed", "level": "error",
     "direction": "loosens", "message": "Removed property volume", "rule_id": "property-added-or-removed"},
    {"path": "version", "change_type": "updated", "level": "info", "direction": "untested",
     "message": "Changed contract at version from '1.0.0' to '1.1.0'", "rule_id": "metadata-or-unknown-change"}]}
_ADDED = {"v1": "old.yaml", "v2": "new.yaml", "perspective": "consumer", "summary": [], "entries": [
    {"path": "schema.price_daily.properties.currency", "change_type": "added", "level": "info",
     "direction": "tightens", "message": "Added property currency", "rule_id": "property-added-or-removed"}]}


def test_parse_breaking_returns_the_error_entries():
    errs = b.parse_breaking(1, json.dumps(_REMOVED), "")
    assert [e["message"] for e in errs] == ["Removed property volume"]


def test_parse_breaking_returns_nothing_for_a_compatible_change():
    assert b.parse_breaking(0, json.dumps(_ADDED), "") == []


def test_parse_breaking_raises_when_the_tool_printed_no_json():
    # what 1.2.12 does for an unreadable contract: exit 1, an error on stderr, nothing on stdout
    with pytest.raises(b.ToolError, match="does not exist"):
        b.parse_breaking(1, "", "Error: The file 'nope.yaml' does not exist.")


def test_parse_breaking_raises_when_exit_code_and_findings_disagree():
    with pytest.raises(b.ToolError):
        b.parse_breaking(1, json.dumps(_ADDED), "")          # exit 1 with no error entry
    with pytest.raises(b.ToolError):
        b.parse_breaking(0, json.dumps(_REMOVED), "")        # exit 0 with an error entry


# ── run_breaking: a version that is not a valid ODCS contract is never diffed ───────────────────────
# Observed 2026-12-28 on 1.2.12: `breaking` on a YAML that is not a contract (`not: a contract`) auto-converts it as an
# EMPTY legacy DCS contract and exits 0, every difference reported as `info`. Diffing it would be a silent pass.
def test_run_breaking_refuses_an_old_version_that_is_not_a_valid_contract():
    ran = []
    with pytest.raises(b.ToolError, match="old version is not a valid ODCS contract"):
        b.run_breaking("not: a contract", _contract("2.0.0"),
                       lint=lambda p: (False, "missing kind") if "not:" in p.read_text() else (True, ""),
                       run=lambda *a, **k: ran.append(a))
    assert ran == []                                       # breaking never ran


def test_run_breaking_refuses_a_new_version_that_is_not_a_valid_contract():
    with pytest.raises(b.ToolError, match="new version is not a valid ODCS contract"):
        b.run_breaking(_contract("2.0.0"), "not: a contract",
                       lint=lambda p: (False, "x") if "not:" in p.read_text() else (True, ""),
                       run=lambda *a, **k: None)


# ── parse_lint: only a clean `passed` is valid ───────────────────────────────────────────────────────
# Observed 2026-12-28 on 1.2.12: `lint` on `not: a contract` exits 0 with result "warning" ("Check that data contract is
# an ODCS contract": it was auto-converted as a legacy DCS contract). Exit 0 therefore proves nothing; the 10 lab
# contracts lint with result "passed" and no warning at all, so the gate holds them to that.
def _lint_report(result, checks):
    return json.dumps({"datacontractCliVersion": "1.2.12", "result": result,
                       "checks": [{"result": r, "name": n} for r, n in checks]})


def test_parse_lint_accepts_only_passed():
    ok, _ = b.parse_lint(0, _lint_report("passed", [("passed", "Data contract is valid against ODCS v3.1.0")]))
    assert ok


def test_parse_lint_rejects_a_warning_even_on_exit_0():
    ok, why = b.parse_lint(0, _lint_report("warning", [("passed", "Data contract is syntactically valid"),
                                                       ("warning", "Check that data contract is an ODCS contract")]))
    assert not ok and "Check that data contract is an ODCS contract" in why


def test_parse_lint_rejects_a_failure():
    ok, why = b.parse_lint(1, _lint_report("failed", [("failed", "valid against ODCS v3.1.0")]))
    assert not ok


def test_parse_lint_raises_when_there_is_no_report():
    with pytest.raises(b.ToolError, match="no lint report"):
        b.parse_lint(1, "")
