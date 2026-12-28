"""The nightly ODCS contract test (B274): datacontract-cli `test` on every contract, against live Trino.

Each contract in /app/contracts declares a table's columns (name, type) and its quality rules. `datacontract test`
reads the table through Trino and checks all of it. It replaced `check-odcs-contracts.sh --check-schema`, which ran by
hand and checked only that each column exists; on its first run `test` found four finance date columns declared varchar.

datacontract-cli lives in its own venv (/opt/datacontract-venv, requirements-datacontract.txt): its pins (ibis, pandas,
pyarrow) are not dagster's, the same reason Soda and GE have theirs. It runs as a subprocess, as the pod's own Trino
login (`dbt`), TLS verified against the lab CA. Fail closed: a contract whose report is missing, or anything but
"passed", is a failure; every contract runs even after one fails, so one run names every broken contract.
Dagster-free on purpose (tests/test_odcs_contracts.py loads it in isolation); the op is in definitions.py.
"""
import dataclasses
import json
import os
import pathlib
import subprocess  # nosec B404 — runs the venv's datacontract binary with a fixed argument list, never a shell
import tempfile

CONTRACTS_DIR = "/app/contracts"
DATACONTRACT = "/opt/datacontract-venv/bin/datacontract"
_CA = "/etc/weyland-ca/rootCA.pem"   # the same default as trino_auth.ca_path()


@dataclasses.dataclass
class Result:
    contract: str
    ok: bool
    failures: list


def parse_report(returncode, report_text):
    """A `test --output-format json` report -> (ok, [why]). Only result "passed" with exit 0 is ok."""
    try:
        report = json.loads(report_text)
        result = report["result"]
    except (ValueError, KeyError, TypeError):
        return False, [f"no test report (exit {returncode}): the run did not finish"]
    if result == "passed" and returncode == 0:
        return True, []
    why = [f"{c.get('result')}: {c.get('name')}" + (f" ({c['reason']})" if c.get("reason") else "")
           for c in report.get("checks", []) if c.get("result") != "passed"]
    if result == "passed":
        why = [f"the report says passed, but datacontract ended with exit {returncode}"]
    return False, why or [f"result {result!r} (exit {returncode}) with no failing check named"]


def datacontract_env(environ=None):
    """The subprocess environment: the pod's Trino login under datacontract-cli's names, and the lab CA."""
    env = dict(os.environ if environ is None else environ)
    for name in ("TRINO_USER", "TRINO_PASSWORD"):
        if not env.get(name):
            raise RuntimeError(f"{name} is not set: Trino takes a password only (B233); the pod needs the trino-dbt "
                               f"Secret")
    env["DATACONTRACT_TRINO_USERNAME"] = env["TRINO_USER"]
    env["DATACONTRACT_TRINO_PASSWORD"] = env["TRINO_PASSWORD"]
    env["REQUESTS_CA_BUNDLE"] = env.get("TRINO_CA", _CA)
    return env


def run_all(root=CONTRACTS_DIR, env=None, run=subprocess.run, binary=DATACONTRACT):
    """`datacontract test` on every *.odcs.yaml under root, in order; never stops at the first failure."""
    files = sorted(pathlib.Path(root).rglob("*.odcs.yaml"))
    if not files:
        raise RuntimeError(f"no *.odcs.yaml under {root}: nothing tested is not a pass")
    env = datacontract_env() if env is None else env
    results = []
    with tempfile.TemporaryDirectory() as d:
        for i, f in enumerate(files):
            out = os.path.join(d, f"report-{i}.json")
            p = run([binary, "test", "--output-format", "json", "--output", out, str(f)],  # nosec B603
                    capture_output=True, text=True, env=env, timeout=600)
            text = pathlib.Path(out).read_text(encoding="utf-8") if os.path.exists(out) else ""
            ok, why = parse_report(p.returncode, text)
            results.append(Result(str(f), ok, why))
    return results


def summarize(results):
    """(number passed, text naming each failed contract and why)."""
    lines = []
    for r in results:
        if not r.ok:
            lines.append(f"{r.contract}:")
            lines.extend(f"  - {w}" for w in r.failures)
    return sum(r.ok for r in results), "\n".join(lines)
