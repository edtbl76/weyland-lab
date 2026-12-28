#!/usr/bin/env python3
"""ODCS contract compatibility gate (B274): fail a contract change that breaks its consumers.

WHY: `check-odcs-contracts.sh` checks that each contract is well-formed. Nothing compared a changed contract with
its previous version, so a change that removed a column or narrowed a type passed CI unflagged.

HOW: CI here runs on `main` after a push (manual and cron pipelines; there is no PR event), so there is no "PR base"
to diff against. The gate walks each contract's own git history (`git log --follow`, so a rename keeps its past)
and runs datacontract-cli `breaking` on every consecutive pair of versions inside the contract's CURRENT major
version. An uncommitted edit counts as the newest version, so a local run checks a change before it is pushed.
  - a breaking pair inside one major          -> fail: bump the major, or make the change compatible
  - a new major version                       -> a fresh baseline; the older major is never diffed
  - no earlier version inside the major       -> pass, and SAY so ("no previous version"), never silently
  - the major went down between two versions  -> fail
Every contract is also linted (`datacontract lint`) against the ODCS standard.

  usage: scripts/check_odcs_breaking.py [--root <contracts dir>]

EXIT: 0 every contract passes; 1 a contract is breaking, invalid, or unversioned; 2 the gate could not run
(no contracts, a shallow clone, git or datacontract-cli failed). A could-not-run is never a pass.
Runbook: docs/runbooks/data-contracts.md. Tests: scripts/tests/test_check_odcs_breaking.py.
"""
import argparse
import dataclasses
import json
import os
import pathlib
import re
import subprocess  # nosec B404 — runs git and datacontract-cli with fixed argument lists, never a shell
import sys
import tempfile

_ROOT = pathlib.Path(__file__).resolve().parent.parent
_CONTRACTS = _ROOT / "nodes/mother/lab/weyland-platform/services/weyland-dagster/contracts"
_DATACONTRACT = os.environ.get("DATACONTRACT_BIN", "datacontract")
_SEMVER = re.compile(r"^version:\s*['\"]?(\d+)\.(\d+)\.(\d+)['\"]?\s*$", re.MULTILINE)


class GitError(Exception):
    pass


class ToolError(Exception):
    pass


@dataclasses.dataclass
class Result:
    ok: bool
    message: str


@dataclasses.dataclass
class Version:
    label: str      # a short sha, or "working tree"
    text: str


def version_of(text):
    """(major, minor, patch) from a contract's top-level `version:`, or None."""
    m = _SEMVER.search(text)
    return tuple(int(x) for x in m.groups()) if m else None


def _fmt(v):
    return ".".join(map(str, v))


class Git:
    """The real git, run in the repo root."""

    def _run(self, *args):
        p = subprocess.run(["git", *args], cwd=_ROOT, capture_output=True, text=True)  # nosec B603 B607
        if p.returncode != 0:
            raise GitError(f"git {' '.join(args)}: {p.stderr.strip()}")
        return p.stdout

    def is_shallow(self):
        return self._run("rev-parse", "--is-shallow-repository").strip() == "true"

    def log_follow(self, path):
        """[(sha, path at that commit)] newest first, following renames."""
        out = self._run("log", "--follow", "--format=%x00%H", "--name-only", "--", path)
        entries = []
        for block in out.split("\0")[1:]:
            lines = [ln for ln in block.splitlines() if ln.strip()]
            if len(lines) >= 2:
                entries.append((lines[0], lines[-1]))
        return entries

    def show(self, sha, path):
        return self._run("show", f"{sha}:{path}")

    def read_worktree(self, path):
        p = _ROOT / path
        return p.read_text(encoding="utf-8") if p.exists() else None


def history(path, git):
    """The contract's versions, newest first: the working tree (when it differs from the last commit), then each
    commit that touched it. Stops at a commit where the file did not exist: what came before is another file."""
    versions = []
    for sha, p in git.log_follow(path):
        try:
            versions.append(Version(sha[:8], git.show(sha, p)))
        except GitError:
            break
    work = git.read_worktree(path)
    if work is not None and (not versions or work != versions[0].text):
        versions.insert(0, Version("working tree", work))
    return versions


def check_contract(path, git, breaking):
    versions = history(path, git)
    if not versions:
        return Result(False, f"{path}: no version found in the working tree or in git")
    newest = version_of(versions[0].text)
    if newest is None:
        return Result(False, f"{path}: its version is not semver x.y.z")
    chain = [versions[0]]
    for v in versions[1:]:
        ver = version_of(v.text)
        if ver is None or ver[0] < newest[0]:
            break                                   # an older major (or a pre-semver past): not this baseline
        if ver[0] > newest[0]:
            return Result(False, f"{path}: the version went backwards, {_fmt(ver)} ({v.label}) -> {_fmt(newest)}")
        chain.append(v)
    if len(chain) == 1:
        return Result(True, f"{path}: {_fmt(newest)}, no previous version within major {newest[0]} (a new baseline)")
    problems = []
    for new, old in zip(chain, chain[1:]):
        if new.text == old.text:
            continue
        for e in breaking(old.text, new.text):
            problems.append(f"  {_fmt(version_of(old.text))} -> {_fmt(version_of(new.text))} ({old.label} -> "
                            f"{new.label}): {e.get('path', '?')}: {e.get('message', '')}")
    if problems:
        return Result(False, f"{path}: breaking change inside major {newest[0]}; bump the major version or make the "
                             f"change compatible:\n" + "\n".join(problems))
    return Result(True, f"{path}: {_fmt(newest)}, {len(chain)} versions in major {newest[0]}, none breaking")


def parse_breaking(returncode, stdout, stderr):
    """datacontract `breaking --output-format json` -> the error-level entries. Raises ToolError when the tool did
    not produce a verdict, or when its exit code and its findings disagree."""
    try:
        report = json.loads(stdout)
        entries = report["entries"]
    except (ValueError, KeyError, TypeError):
        raise ToolError(f"datacontract breaking gave no JSON verdict (exit {returncode}): {stderr.strip()[-400:]}")
    errors = [e for e in entries if e.get("level") == "error"]
    if (returncode == 1) != bool(errors) or returncode not in (0, 1):
        raise ToolError(f"datacontract breaking exited {returncode} with {len(errors)} error finding(s)")
    return errors


def parse_lint(returncode, report_text):
    """datacontract `lint --output-format json` report -> (ok, why). Only an overall "passed" is ok: 1.2.12 exits 0
    with result "warning" for a YAML that is not an ODCS contract at all (it auto-converts it as a legacy one)."""
    try:
        report = json.loads(report_text)
        result = report["result"]
    except (ValueError, KeyError, TypeError):
        raise ToolError(f"datacontract lint wrote no lint report (exit {returncode})")
    if result == "passed" and returncode == 0:
        return True, ""
    flagged = [f"{c.get('result')}: {c.get('name')}" for c in report.get("checks", []) if c.get("result") != "passed"]
    return False, f"lint result {result!r}: " + ("; ".join(flagged) or "no check named")


def run_lint(path):
    with tempfile.TemporaryDirectory() as d:
        out = pathlib.Path(d, "lint.json")
        p = subprocess.run([_DATACONTRACT, "lint", "--output-format", "json", "--output", str(out), str(path)],  # nosec B603
                           capture_output=True, text=True)
        return parse_lint(p.returncode, out.read_text(encoding="utf-8") if out.exists() else "")


def run_breaking(old_text, new_text, lint=run_lint, run=subprocess.run):
    """The error findings between two contract versions. Both are linted first: `breaking` (1.2.12) reads a YAML that
    is not an ODCS contract as an EMPTY legacy contract and exits 0, so an unlinted diff could pass silently."""
    with tempfile.TemporaryDirectory() as d:
        old, new = pathlib.Path(d, "old.odcs.yaml"), pathlib.Path(d, "new.odcs.yaml")
        old.write_text(old_text, encoding="utf-8")
        new.write_text(new_text, encoding="utf-8")
        for side, path in (("old", old), ("new", new)):
            ok, out = lint(path)
            if not ok:
                raise ToolError(f"the {side} version is not a valid ODCS contract, so no diff can be trusted: "
                                f"{out[-400:]}")
        p = run([_DATACONTRACT, "breaking", "--output-format", "json", str(old), str(new)],  # nosec B603
                capture_output=True, text=True)
    return parse_breaking(p.returncode, p.stdout, p.stderr)


def main(argv=None, git=None, breaking=run_breaking, lint=run_lint):
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=str(_CONTRACTS))
    a = ap.parse_args(argv)
    git = git or Git()
    root = pathlib.Path(a.root)
    files = sorted(root.rglob("*.odcs.yaml"))
    if not files:
        print(f"no *.odcs.yaml under {root}: nothing to check is not a pass (exit 2)", file=sys.stderr)
        return 2
    try:
        if git.is_shallow():
            print("shallow clone: the contracts' history is incomplete, so a breaking change could hide (exit 2). "
                  "Fetch the full history (git fetch --unshallow) first.", file=sys.stderr)
            return 2
        bad = 0
        for f in files:
            rel = os.path.relpath(f, _ROOT) if f.is_relative_to(_ROOT) else str(f)
            ok, out = lint(f)
            if not ok:
                bad += 1
                print(f"FAIL {rel}: datacontract lint\n{out}", file=sys.stderr)
                continue
            r = check_contract(rel, git, breaking)
            if r.ok:
                print(f"ok   {r.message}")
            else:
                bad += 1
                print(f"FAIL {r.message}", file=sys.stderr)
    except (GitError, ToolError) as e:
        print(f"could not run (exit 2): {e}", file=sys.stderr)
        return 2
    if bad:
        print(f"{bad} of {len(files)} contract(s) failed.", file=sys.stderr)
        return 1
    print(f"OK: {len(files)} contract(s) lint clean and no change breaks a consumer.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
