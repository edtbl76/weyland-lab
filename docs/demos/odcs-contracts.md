# Demo — ODCS data contracts + conformance (B157, B274)

The Open Data Contract Standard (ODCS v3.1 since B274) is the one declarative shape for the mesh's data
contracts: generated from the existing substance, and held by three checks (the lab's required fields, the
standard plus "no change breaks a consumer" in CI, and a nightly live test). Runbook:
[data-contracts.md](../runbooks/data-contracts.md); decision: [ADR-0023](../adr/0023-adopt-datacontract-cli-and-standard-odcs-contracts.md). Flow:
[flow-odcs-contracts.md](../diagrams/flow-odcs-contracts.md); decision + subset:
[data-contracts-odcs.md](../concepts/data-contracts-odcs.md).

## The point

Contract material existed everywhere (dbt tests, Soda, DataHub) and nowhere as *the* contract, and nothing
failed on a malformed one. Now every data product has one `*.odcs.yaml`, and CI fails if it drifts.

## CLI walkthrough (RUN against live infra)

**1. Generate a contract from the substance** (Trino columns+types · Soda rules · dbt descriptions):

```
set -a && . scripts/.env && set +a   # B233: Trino takes a login over HTTPS (updated 2026-10-23, not yet re-run)
TRINO_HTTP=https://192.168.1.233:30843 TRINO_USER=emangini TRINO_PASSWORD="$TRINO_PW_EMANGINI" \
  TRINO_CA="$(mkcert -CAROOT)/rootCA.pem" python3 scripts/gen_odcs_contract.py \
  --domain music --product "Genre Taxonomy" --table iceberg.dbt.mart_fma_genre_tree \
  --id weyland-music-genre-taxonomy --out nodes/.../contracts/music/genre_taxonomy.odcs.yaml
```

RUN 2026-09-05 — produced all 6 music/health contracts (finance's 4 were hand-authored as the pattern).

**2. The lab's required fields** — every `*.odcs.yaml` carries an owner, a purpose, a data product (no cluster):

```
bash scripts/check-odcs-contracts.sh --list
# ✓ x10 ; "OK — 10 ODCS contract(s) conform to the adopted subset."
```

**3. Standard ODCS, and no change breaks a consumer** (B274) — CI step `odcs-breaking`; the pre-push command is in
[data-contracts.md § Change a contract](../runbooks/data-contracts.md#change-a-contract):

```
DATACONTRACT_BIN=/tmp/dcv/bin/datacontract python3 scripts/check_odcs_breaking.py
# ok … 2.0.0, no previous version within major 2 (a new baseline)   x10
# OK: 10 contract(s) lint clean and no change breaks a consumer.
```

RUN 2026-12-28 (datacontract-cli 1.2.12) on `market_prices` and three edited copies:

| Change | `breaking` |
|---|---|
| column `volume` removed | ERROR `Removed property volume`, exit 1 |
| `volume` `bigint` to `integer` | ERROR `Changed type … from 'bigint' to 'integer'`, exit 1 |
| `open` `number` to `integer` (logical) | ERROR, exit 1 |
| optional column `currency` added | INFO only, exit 0 |

**4. The live tables match their contracts** (B274) — `datacontract test`, nightly in `odcs_contract_test_job`
(01:50). Run it now, or one contract from rogueone: [data-contracts.md § Test the live tables now](../runbooks/data-contracts.md#test-the-live-tables-now).

RUN 2026-12-28 against live Trino (HTTPS, the lab CA): **10 of 10 contracts, 238 checks passed**, after the first run
found 4 finance date columns declared `varchar` (Trino: `date`), which the old `--check-schema` had passed. RUN 2026-12-28 in-cluster, the shipped job (`git-b6eec42e`, launched
with the runbook command, run `a09f2ed4`): `SUCCESS`, log `ODCS contract test: 10 of 10 contracts passed`. CI's
`odcs-breaking` step: green in pipelines 915 and 916 (`OK: 10 contract(s) lint clean and no change breaks a consumer.`).

**The negative cases — prove the gates can fail:**

```
# lab fields: a non-semver version → exit 1 (bats: odcs-contracts.bats)
# breaking:   a removed column / a narrowed type → exit 1 (table above)
# test:       a quality bound broken on purpose (max(tempo) <= 1) → exit 1, "Actual … was 243.372" (RUN 2026-12-28)
# fail closed: Trino unreachable → exit 1, every check failed; no lab CA → CERTIFICATE_VERIFY_FAILED (RUN 2026-12-28)
# fail closed: a YAML that is not a contract → refused, never diffed (test_check_odcs_breaking.py)
```

**5. dbt `contract: enforced`** — a mart schema change is caught at build, not just by the gate. Confirmed
by live `dbt build`s across **all three domains'** marts (contract types = verbatim Trino types):

```
# finance (4 marts)
dbt build --select mart_macro_indicators mart_company_financials mart_price_daily mart_price_features
# PASS=16 WARN=0 ERROR=0

# music + health product marts (contract: enforced on all 6)
dbt build --select mart_spotify_audio mart_artist_popularity mart_fma_genre_tree \
  mart_state_health_trends mart_country_health mart_personality_by_country
# PASS=32 WARN=0 ERROR=0 — the contracts hold against the real schema in every domain
```

**6. Products-without-contracts** — no data product ships uncontracted:

```
pytest tests/test_product_contract_coverage.py   # 10/10 Music/Health/Finance products contracted
```

## UI walkthrough (eyes-on)

1. Open **https://datahub.weyland.lab** → a finance/music/health dataset → **Contract** tab.
   **UAT — confirm:** the DataHub DataContract (the runtime mirror) shows the assertions the ODCS file
   declares; the ODCS YAML in `contracts/<domain>/` is the declarative source it corresponds to.

## Teardown

The contracts, generator and gates are read-only git artifacts; `datacontract test` only reads Trino. The confirming `dbt build` rebuilt the 4
finance marts (idempotent — the same thing the weekly `weyland_dbt_job` does). Nothing to tear down (Trino is reached at
the `trino-lan` NodePort, admitted for rogueone only).
