"""The nightly ODCS contract test (B274): datacontract-cli `test` on every contract, against live Trino.

It replaced `check-odcs-contracts.sh --check-schema`, which ran by hand and checked only that each declared column
exists. `test` also checks each column's type and runs the contract's quality rules; on its first run it found four
finance date columns declared varchar. These tests pin the decisions: every contract runs even after one fails; only a
report whose result is "passed" passes; an unreachable store, a missing report or a missing login is a failure, never a
skip. The two reports parsed below are trimmed from what datacontract-cli 1.2.12 wrote on 2026-12-28, against Trino
(passed) and against a closed port (failed), not an assumed shape.
"""
import json
import os
import subprocess

import pytest


@pytest.fixture
def m(odcs_contracts):
    """The dagster-free module under test (conftest.load_isolated)."""
    return odcs_contracts


def _report(result, checks):
    return json.dumps({"datacontractCliVersion": "1.2.12", "dataContractId": "weyland-music-genre-taxonomy",
                       "dataContractVersion": "2.0.0", "server": "trino-dbt", "result": result,
                       "checks": [{"result": r, "name": n, "reason": why} for r, n, why in checks]})


_PASSED = _report("passed", [("passed", "Check that field 'genre_id' is present", None)])
_UNREACHABLE = _report("failed", [("failed", "Check that field 'genre_id' is present",
                                   "Could not read model 'mart_fma_genre_tree': failed to execute: "
                                   "HTTPSConnectionPool(host='trino.data-mesh.svc.cluster.local', port=30999)")])


# ── parse_report ─────────────────────────────────────────────────────────────────────────────────────
def test_a_passed_report_passes(m):
    assert m.parse_report(0, _PASSED) == (True, [])


def test_an_unreachable_store_is_a_failure_naming_the_reason(m):
    ok, why = m.parse_report(1, _UNREACHABLE)
    assert not ok and "Could not read model 'mart_fma_genre_tree'" in why[0]


def test_a_warning_is_not_a_pass(m):
    ok, why = m.parse_report(0, _report("warning", [("warning", "unknown fields", "physicalName")]))
    assert not ok and "unknown fields" in why[0]


def test_no_report_is_a_failure_not_a_skip(m):
    ok, why = m.parse_report(1, "")
    assert not ok and "no test report" in why[0]


def test_exit_code_and_result_must_agree(m):
    ok, why = m.parse_report(1, _PASSED)
    assert not ok and "exit 1" in why[0]


# ── the environment handed to datacontract-cli ───────────────────────────────────────────────────────
def test_the_pod_login_and_the_lab_ca_go_to_datacontract(m, monkeypatch):
    monkeypatch.setenv("TRINO_USER", "dbt")
    monkeypatch.setenv("TRINO_PASSWORD", "pw")
    monkeypatch.setenv("TRINO_CA", "/etc/weyland-ca/rootCA.pem")
    env = m.datacontract_env()
    assert env["DATACONTRACT_TRINO_USERNAME"] == "dbt" and env["DATACONTRACT_TRINO_PASSWORD"] == "pw"
    assert env["REQUESTS_CA_BUNDLE"] == "/etc/weyland-ca/rootCA.pem"     # TLS verified against the lab CA


def test_no_trino_password_fails_before_anything_runs(m, monkeypatch):
    monkeypatch.setenv("TRINO_USER", "dbt")
    monkeypatch.delenv("TRINO_PASSWORD", raising=False)
    with pytest.raises(RuntimeError, match="TRINO_PASSWORD"):
        m.datacontract_env()


# ── run_all ──────────────────────────────────────────────────────────────────────────────────────────
def _tree(tmp_path, *names):
    for n in names:
        p = tmp_path / n
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text("apiVersion: v3.1.0\n")
    return tmp_path


def _fake_run(reports):
    """A fake subprocess.run: writes the canned report for each contract to the --output path."""
    calls = []

    def run(cmd, **kw):
        calls.append(cmd)
        contract = os.path.basename(cmd[-1])
        rc, text = reports[contract]
        out = cmd[cmd.index("--output") + 1]
        if text:
            with open(out, "w") as f:
                f.write(text)
        return subprocess.CompletedProcess(cmd, rc, "", "")
    run.calls = calls
    return run


def test_every_contract_runs_even_after_one_fails(m, tmp_path):
    root = _tree(tmp_path, "finance/a.odcs.yaml", "music/b.odcs.yaml")
    run = _fake_run({"a.odcs.yaml": (1, _UNREACHABLE), "b.odcs.yaml": (0, _PASSED)})
    results = m.run_all(str(root), env={}, run=run)
    assert [(os.path.basename(r.contract), r.ok) for r in results] == [("a.odcs.yaml", False), ("b.odcs.yaml", True)]
    assert len(run.calls) == 2
    cmd = run.calls[0]
    assert cmd[1:4] == ["test", "--output-format", "json"]              # the JSON report, read below


def test_no_contracts_is_an_error_not_a_pass(m, tmp_path):
    with pytest.raises(RuntimeError, match="no .*odcs.yaml"):
        m.run_all(str(tmp_path), env={}, run=_fake_run({}))


def test_summary_counts_and_names_the_failures(m, tmp_path):
    root = _tree(tmp_path, "finance/a.odcs.yaml", "music/b.odcs.yaml")
    results = m.run_all(str(root), env={}, run=_fake_run({"a.odcs.yaml": (1, _UNREACHABLE),
                                                         "b.odcs.yaml": (0, _PASSED)}))
    passed, text = m.summarize(results)
    assert passed == 1
    assert "a.odcs.yaml" in text and "Could not read model" in text and "b.odcs.yaml" not in text
