# Adopt datacontract-cli, and move the data contracts onto standard ODCS v3.1

## Status

accepted

Date: 2026-12-28 (owner: "yes", to ADOPT and to moving the contracts onto standard ODCS)

## Context and Problem Statement

The mesh's 10 data contracts are ODCS files (B157, 2026-09-05), checked in CI by `scripts/check-odcs-contracts.sh`.
Two gaps remained. Nothing compared a changed contract with its previous version, so a change that removed a column
or narrowed a type passed CI. And the live check (`--check-schema`: each declared column exists in Trino) ran only by
hand. B274 spiked Entropy Data's open-source `datacontract-cli` (MIT, PyPI), which has `breaking` (compare two
versions) and `test` (check a contract against the live store), to decide whether it closes both.

The spike (datacontract-cli 1.2.12, 2026-12-28) found a third problem first: **the tool rejected all 10 contracts.**
They were a lab dialect of ODCS, not ODCS:
* `quality` sat at the top level, where ODCS has none; the rules were Soda strings (`not_null`, `min(x) >= 0`).
* the Trino server had no `host`/`port`, and carried a `physicalName` ODCS does not define;
* each table's `physicalName` was the fully qualified `catalog.schema.table`, where ODCS wants the table.

`docs/concepts/data-contracts-odcs.md` had said the contracts were "portable and tool-friendly". The first tool to
read them disagreed.

## Decision Drivers

* Fail closed: a gate that cannot read a contract, or reach the store, must fail, never pass.
* Never turn off TLS verification: Trino is HTTPS with a private CA (B233).
* $0 and self-hosted: no Entropy Data SaaS (its hosted Data Mesh Manager overlaps DataHub and Port).
* Keep the lab's stricter requirements (an owner, a purpose, a data product), which ODCS leaves optional.
* CI runs on `main` after a push (manual and cron pipelines, no PR event), so there is no PR base to diff against.

## Considered Options

* **ADOPT, moving the contracts onto standard ODCS v3.1** so the tool reads them as they are.
* **ADOPT, but keep the lab dialect** and translate each contract to ODCS in CI before every tool call.
* **DON'T ADOPT:** extend `check-odcs-contracts.sh` with a hand-written diff and keep `--check-schema` manual.

## Decision Outcome

Chosen option: **ADOPT, moving the contracts onto standard ODCS v3.1.** Measured on the spike:

| Check | Result |
|---|---|
| `lint`, contracts as they were | 0 of 10 valid |
| `lint`, after the move to ODCS v3.1 | 10 of 10 valid, no warnings |
| `breaking`: removed column / narrowed physical type / narrowed logical type | each flagged ERROR, exit 1 |
| `breaking`: added optional column | INFO only, exit 0 |
| `test` vs live Trino, the lab CA in `REQUESTS_CA_BUNDLE` | ran; without the CA, `CERTIFICATE_VERIFY_FAILED` |
| `test` with the store unreachable | exit 1, every check failed, never skipped |
| `test` vs `--check-schema` on all 10 | `test` found 4 finance date columns declared `varchar` (Trino: `date`); `--check-schema` passed all 10, checking presence only |
| `test` with one quality bound broken on purpose (`tempo <= 1`) | exit 1, reported the actual 243.372 |

What shipped:
* **The contracts:** all 10 at `apiVersion: v3.1.0`, `version: 2.0.0` (a new major: the shape and four types
  changed), quality checks on the table or column they name, the 4 type drifts fixed. `scripts/gen_odcs_contract.py`
  emits this shape, and fails on a Soda rule it cannot map rather than dropping it.
* **CI, step `odcs-breaking`:** `scripts/check_odcs_breaking.py` lints every contract and runs `breaking` on every
  consecutive pair of versions inside each contract's current major version, walked from git history. A breaking
  change fails unless the major version was bumped; a contract with no earlier version in its major passes and says
  so; a shallow clone, a tool error or an invalid version is exit 2.
* **Nightly, `odcs_contract_test_job` (Dagster, 01:50):** `test` on every contract, from an isolated venv in the
  user-code image, as the pod's own Trino login (`dbt`). Any contract not "passed" fails the run; the freshness
  watchdog alerts on a failed or a stale run.
* **Retired:** `check-odcs-contracts.sh --check-schema` (it now exits 2 and names the job). The script keeps the
  lab's own required fields.

Keeping the dialect was rejected: a translation layer in front of every call is a second contract format to keep in
step, and the contracts would still not be ODCS. Not adopting was rejected: a hand-written diff re-implements what
`breaking` already does, and `--check-schema` provably missed type drift.

### Consequences

* Good, because a contract change that breaks consumers now fails CI, and live drift in type, presence or quality
  surfaces within a day instead of at the next close-out.
* Good, because the contracts are now ODCS that any ODCS tool can read.
* Bad, because datacontract-cli's Trino extra adds about 0.5 GB to the Dagster user-code image (ibis, pandas,
  pyarrow), in its own venv.
* Bad, because 1.2.12 has two fail-open paths that the gate has to close itself: `lint` and `breaking` both read a
  YAML that is not an ODCS contract as an empty legacy contract and exit 0. `check_odcs_breaking.py` accepts only a
  lint result of "passed" and lints both versions before any diff.
* Bad, because `lint` validates against the contract's declared ODCS version while `breaking` and `test` use the
  newest, so a contract must declare v3.1.0 or later for all three to agree.
* Neutral: the 1.2.12 lint warns that `servers[].physicalName`-style unknown fields become errors in January 2027;
  the migrated contracts carry none.

**Revisit when:** datacontract-cli's next major (announced for January 2027) changes its rules, ODCS publishes a
version the tool does not read, or the Dagster image's size becomes a constraint.

## More Information

* Concept and decision record: [docs/concepts/data-contracts-odcs.md](../concepts/data-contracts-odcs.md).
* Runbook: [docs/runbooks/data-contracts.md](../runbooks/data-contracts.md). Demo:
  [docs/demos/odcs-contracts.md](../demos/odcs-contracts.md).
* Backlog B274 (Linear EMA-386). Builds on B157 (the ODCS adoption) and B233 (Trino authentication).
