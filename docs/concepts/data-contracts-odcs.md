# Data contracts on the mesh — ODCS adoption decision (B157, B274)

> **B274 (2026-12-28) changed three things here** ([ADR-0023](../adr/0023-adopt-datacontract-cli-and-standard-odcs-contracts.md)):
> the contracts are now **standard ODCS v3.1**, not a lab dialect of it (the first ODCS tool to read them,
> datacontract-cli 1.2.12, rejected all 10); CI runs datacontract-cli `breaking`, so a change that breaks a consumer
> fails; and `datacontract test` runs nightly against live Trino, replacing `--check-schema`. Runbook:
> [runbooks/data-contracts.md](../runbooks/data-contracts.md). The lab's stricter required fields below still hold.

**Decision: adopt the Open Data Contract Standard (ODCS, Bitol / Linux Foundation) v3 as the canonical,
declarative shape for the mesh's data contracts — a justified lab SUBSET, not the full enterprise spec —
with a CI conformance gate.** This is the B157 evaluation and its outcome; it is also follow-up **E** of the
B158 self-serve-planes audit, which found the mesh had contract *substance* everywhere and a contract
*standard* nowhere.

## The problem ODCS solves here

The mesh already carried contract-ish material, but scattered across four surfaces, none of them the
contract:

- **dbt** `schema.yml` — column descriptions + `unique`/`not_null` tests (but no `contract: enforced`).
- **Soda** `checks/*.yml` — row-count, null, duplicate, freshness DQ rules.
- **DataHub** `DataContract` entities — `emit_data_contracts` bundles the Soda/GE/asset-check assertions per
  dataset at runtime.
- **DomainConfig** — owner, domain, the stores a dataset fans out to.

Nothing expressed a dataset's contract *as one declarative artifact*, and nothing *failed* when a contract
was incomplete. A consumer had to read four places to learn what a product guarantees.

## Why ODCS, and why a subset

ODCS is the emerging open standard (Bitol, under the Linux Foundation) for exactly this — one YAML file per
contract carrying fundamentals, schema (logical + physical), quality, SLAs, team, and support. Adopting the
*standard* (rather than inventing a bespoke shape) is meant to make the contracts portable and tool-friendly. Until
B274 they were not: they put `quality` at the top level as Soda strings and named tables fully qualified, so no ODCS
tool could read them. Since B274 they follow the standard exactly.

The full v3 spec is broad (servers, roles with granular access, pricing, SLA micro-properties,
custom-property namespaces). A $0 single-node lab does not need pricing or fine-grained access tiers. So we
adopt a **subset** — the fields that make a contract *usable and governable here* — and leave the rest
available (ODCS is extensible; unused sections are simply absent).

### The adopted subset (what every `*.odcs.yaml` must carry)

| Section | Fields | Sourced from |
|---|---|---|
| **Fundamentals** | `apiVersion: v3.x` · `kind: DataContract` · `id` (unique) · `name` · `version` (semver) · `status` · `domain` · `dataProduct` · `tenant` | DomainConfig + the DataHub product taxonomy |
| **description** | `purpose` (required) · `usage` · `limitations` | dbt model descriptions + domain knowledge |
| **servers** | ≥1 server: `type: trino`, `host`, `port`, `catalog`, `schema` (the in-cluster address; a caller elsewhere overrides host/port with `DATACONTRACT_TRINO_HOST` / `_PORT`) | Trino / the storage grid |
| **schema** | per table: `physicalName` (the bare table name) + `properties[]`, each with `name` + `logicalType` (+ `physicalType`, `description`, `required`, `unique`) | Trino physical schema + dbt column docs |
| **quality** | ODCS v3.1 checks on the table or the column they name: `library` (`nullValues`, `duplicateValues`, `rowCount`, with `mustBe…`) and `sql` (a composite key's duplicates, `MIN`/`MAX` bounds); each keeps its Soda rule as `description` | Soda checks + dbt tests, mapped by `gen_odcs_contract.soda_to_odcs` |
| **slaProperties** | `frequency`, `retention` | the land schedule + lakeFS/Nessie versioning |
| **team** | ≥1 member with `role: owner` | DomainConfig owner |
| **support** | a runbook link | the demo/runbook |

### Relationship to the DataHub DataContract

ODCS is the **declarative source of truth** an author writes; the DataHub `DataContract` (via
`emit_data_contracts`) is the **runtime mirror** that shows the same guarantees in the catalog, bundling the
live assertion results. ODCS says *what is promised*; DataHub shows *whether it currently holds*. They are
complementary, not redundant — this adoption does not remove the DataHub contracts.

## What shipped

- **Contracts — all three domains** (10 data products). Finance (`contracts/finance/*.odcs.yaml`, 4)
  hand-authored as the worked pattern; **music + health** (`contracts/{music,health}/*.odcs.yaml`, 6)
  produced by the generator below. Every declared column verified against Trino.
- **Structural conformance gate** — `scripts/check-odcs-contracts.sh` validates every `*.odcs.yaml` against
  the adopted subset (fail-closed: exit 1 malformed, exit 2 could-not-run), 10 bats cases, wired into CI
  (`repo-guards`).
- **Live schema conformance** — *(retired by B274)* `check-odcs-contracts.sh --check-schema` asserted each declared
  column exists in the Trino physical table, by hand at close-out. It checked presence only, and passed four finance
  date columns declared `varchar` that `datacontract test` caught on its first run; the nightly
  `odcs_contract_test_job` replaced it. Since B233 (2026-10-23) Trino takes
  a password, only over HTTPS: the check and the generator below read `TRINO_USER` / `TRINO_PASSWORD` / `TRINO_CA` from
  the environment and refuse to run (exit 2 / a raised error) without a login ([runbooks/trino.md](../runbooks/trino.md)
  § Authentication).
- **Products-without-contracts check** — `tests/test_product_contract_coverage.py` fails if any
  Music/Health/Finance DataHub data product has no ODCS contract (static, in the light lane).
- **Generator** — `scripts/gen_odcs_contract.py` emits a conformant ODCS contract from the substance
  (Trino columns+types, Soda quality rules, dbt descriptions); it produced the music/health contracts and
  bootstraps any new product. Re-running keeps the schema + quality sections in lockstep.
- **dbt `contract: enforced`** — turned on for the finance marts (`dbt/models/marts/finance/schema.yml`,
  `config.contract.enforced: true` + `data_type` per column from Trino), so a mart schema change is caught
  at `dbt build` as well as by the ODCS gate. Validates on the next dbt run.

## The two deploy-time validators

- **`dbt build`** confirms the finance marts' `contract: enforced` (I could not run dbt locally; the
  `data_type`s are verbatim Trino types + every column is declared, so a break is unlikely and would be
  loud). Extending enforcement to the music/health marts follows the identical pattern once a finance run
  confirms it.
- **The code-server load** confirms nothing here (ODCS is data + repo tooling), but the sibling B158
  autodiscovery (F) rides the same load.

The decision (adopt the subset), all-domain contracts, the structural + live + coverage gates, the
generator, and dbt enforcement are done. B157 is complete.

## B274: standard ODCS, compatibility in CI, a nightly live test (2026-12-28)

- **Standard ODCS v3.1.** All 10 contracts moved to `apiVersion: v3.1.0`, `version: 2.0.0` (a new major: the shape
  and four types changed); the generator emits the same shape. `datacontract lint` passes all 10 with no warning.
- **Compatibility in CI** (`odcs-breaking`, `scripts/check_odcs_breaking.py`): `breaking` on every consecutive pair
  of versions inside each contract's current major version, walked from git history. Breaking means a major bump.
- **Nightly live test** (`odcs_contract_test_job`, 01:50): `datacontract test` on every contract from the Dagster
  user-code pod, as the `dbt` login, TLS verified against the lab CA; 10 of 10, 238 checks on 2026-12-28.
- **Two tool quirks the gate closes** (1.2.12): `lint` and `breaking` read a YAML that is not ODCS as an empty legacy
  contract and exit 0, so the gate accepts only a lint result of `passed` and lints both versions before a diff; and
  `lint` validates against the declared ODCS version while `breaking`/`test` use the newest, so contracts declare
  v3.1.0.
- Evidence and the options weighed: [ADR-0023](../adr/0023-adopt-datacontract-cli-and-standard-odcs-contracts.md).
