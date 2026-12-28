# Data contracts (ODCS) — runbook

The mesh's data products each have one contract: an ODCS v3.1 file under
`nodes/mother/lab/weyland-platform/services/weyland-dagster/contracts/<domain>/*.odcs.yaml` (10 today). A contract
declares the table, each column's name and type, and the quality rules the data must meet. Why ODCS, and the lab's own
required fields: [concepts/data-contracts-odcs.md](../concepts/data-contracts-odcs.md). The decision to use
datacontract-cli: [ADR-0023](../adr/0023-adopt-datacontract-cli-and-standard-odcs-contracts.md) (B274).

Three checks hold the contracts, one per question:

| Question | Check | Where it runs |
|---|---|---|
| Does each contract carry the lab's required fields (an owner, a purpose, a data product, a semver version)? | `scripts/check-odcs-contracts.sh` | CI `repo-guards` |
| Is each contract valid ODCS, and does no change break a consumer? | `scripts/check_odcs_breaking.py` (`datacontract lint` + `breaking`) | CI `odcs-breaking` |
| Does the live table still match each contract (columns present, types right, quality rules holding)? | `datacontract test`, `odcs_contract_test_job` | Dagster, nightly 01:50 |

datacontract-cli is pinned at 1.2.12, with the full frozen dependency set in
`services/weyland-dagster/requirements-datacontract.txt` (the same file builds the CI venv and the user-code image's
`/opt/datacontract-venv`).

## Change a contract

Edit the file and change its `version`. The CI gate compares every consecutive pair of versions inside the contract's
current **major** version, from git history:

* a **compatible** change (a new optional column, a looser rule, new prose): bump the minor or patch;
* a **breaking** change (a column removed or renamed, a type narrowed, a column made required): bump the major,
  for example `2.3.0` to `3.0.0`. The new major is a fresh baseline; the older one is never diffed again. Tell the
  consumers first: the major bump is the signal.

Check before the push. An uncommitted edit counts as the newest version, so this checks the change you are making:

[rogueone]
```
docker run --rm -v /home/edwardmangini/IdeaProjects/weyland:/repo:ro -e HOME=/tmp python:3.11.18-slim@sha256:7032841967d07aa3353905945dc186901c89b6b319c61425f4439f677a4a8a34 sh -c 'sh /repo/scripts/ci/apt-install.sh -qq --no-install-recommends git >/dev/null && git config --global --add safe.directory /repo && python -m venv /tmp/dcv && /tmp/dcv/bin/pip install -q --no-cache-dir -r /repo/nodes/mother/lab/weyland-platform/services/weyland-dagster/requirements-datacontract.txt && cd /repo && DATACONTRACT_BIN=/tmp/dcv/bin/datacontract python3 scripts/check_odcs_breaking.py'
```

Expected: one `ok` line per contract, then `OK: 10 contract(s) lint clean and no change breaks a consumer.` A
breaking change prints `FAIL <file>: breaking change inside major N` and each finding. Exit codes: 0 pass, 1 a
contract failed, 2 the check could not run (a shallow clone, git or the tool failed, no contracts). Exit 2 is never a
pass.

## Add a contract

Generate it from what the mesh already knows (Trino columns and types, the Soda rules, the dbt descriptions), then
write the prose by hand. The generator fails on a Soda rule it cannot express in ODCS rather than drop it; add the
mapping to `soda_to_odcs` in `scripts/gen_odcs_contract.py` (with a test) if that happens. Demo:
[demos/odcs-contracts.md](../demos/odcs-contracts.md) step 1. A new contract passes the gate as "no previous version
within major N".

## Test the live tables now

The nightly job is the canonical run. To run it now, launch `odcs_contract_test_job` through Dagster so the run counts
for the watchdog ([dagster.md § Run a job now](dagster.md#run-a-job-now)):

```
kubectl exec -n weyland deploy/dagster-user-code -- python3 -c "import json,urllib.request;q='mutation(\$p:ExecutionParams'+chr(33)+'){launchRun(executionParams:\$p){__typename ... on LaunchRunSuccess{run{runId}} ... on PythonError{message}}}';v={'p':{'selector':{'repositoryLocationName':'weyland_pipeline','repositoryName':'__repository__','jobName':'odcs_contract_test_job'},'runConfigData':{}}};r=urllib.request.Request('http://dagster-webserver.weyland.svc.cluster.local:3000/graphql',data=json.dumps({'query':q,'variables':v}).encode(),headers={'Content-Type':'application/json'});print(json.load(urllib.request.urlopen(r))['data']['launchRun'])"
```

Expected: `LaunchRunSuccess`, then a green run whose log says `ODCS contract test: 10 of 10 contracts passed`. A
failing run names each failed contract and each failed check (`failed: Check that field date has physical type
varchar (expected physical type 'varchar' but the column is 'date')`).

To test one contract from rogueone while editing it (your own Trino login, through the `trino-lan` NodePort, the lab
CA verifying the certificate; the in-cluster name is pinned to the NodePort so the certificate's name check holds):

[rogueone]
```
cd /home/edwardmangini/IdeaProjects/weyland && set -a && . scripts/.env && set +a && DATACONTRACT_TRINO_USERNAME=emangini DATACONTRACT_TRINO_PASSWORD="$TRINO_PW_EMANGINI" docker run --rm --add-host trino.data-mesh.svc.cluster.local:192.168.1.233 -e DATACONTRACT_TRINO_USERNAME -e DATACONTRACT_TRINO_PASSWORD -e DATACONTRACT_TRINO_PORT=30843 -e HOME=/tmp -v /home/edwardmangini/.local/share/mkcert/rootCA.pem:/ca/rootCA.pem:ro -v /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/services/weyland-dagster:/d:ro python:3.11.18-slim@sha256:7032841967d07aa3353905945dc186901c89b6b319c61425f4439f677a4a8a34 sh -c 'python -m venv /tmp/dcv && /tmp/dcv/bin/pip install -q --no-cache-dir -r /d/requirements-datacontract.txt && REQUESTS_CA_BUNDLE=/ca/rootCA.pem /tmp/dcv/bin/datacontract test /d/contracts/finance/market_prices.odcs.yaml'
```

Replace the contract path as needed. The lab CA goes to `datacontract` alone: set for the whole container it would
also be pip's only CA, and pip could not verify PyPI. Expected: a table of checks ending `Data contract is valid`. The NodePort answers
on mother (192.168.1.233), never timberback.

## Failure modes

| Symptom | Cause | What to do |
|---|---|---|
| `odcs_contract_test_job` red, `expected physical type 'X' but the column is 'Y'` | the table's type changed, or the contract was wrong | fix whichever is wrong; a type change that consumers feel is a major bump |
| red, `Could not read model … HTTPSConnectionPool` on every check | Trino unreachable from the pod | [trino.md](trino.md); the run is a failure on purpose, never a skip |
| red, `CERTIFICATE_VERIFY_FAILED` | the lab CA is not reaching the subprocess (`REQUESTS_CA_BUNDLE`) | check `/etc/weyland-ca/rootCA.pem` in the pod; never turn verification off |
| red before any test, `TRINO_PASSWORD is not set` | the pod lost the `trino-dbt` Secret | [trino.md § Authentication](trino.md#authentication-b233-2026-10-23) |
| CI `odcs-breaking` exit 2, `shallow clone` | the step's history fetch failed | re-run; the step unshallows a private copy of `.git` (`/tmp/odcs-git`) before the check, never the shared workspace (unshallowing the workspace broke `sonar-gate`'s blame, pipeline 915) |
| CI exit 2, `not a valid ODCS contract, so no diff can be trusted` | an old version inside the current major does not lint | that version was committed broken; bump the major to start a fresh baseline |
| `lint result 'warning'` | the file is not standard ODCS (1.2.12 auto-converts a non-ODCS YAML and only warns) | fix the field the warning names; the gate accepts only `passed` |

## Upgrade datacontract-cli

Pick a release at least 14 days old. In a throwaway `python:3.11.18-slim` container (the user-code image's Python),
install it with every transitive dependency held to a release at least 14 days old, `pip freeze --all`, and replace
the pins in `requirements-datacontract.txt` (keep its header). Then run this runbook's three commands, and check that
1.2.12's two fail-open paths are still closed: `datacontract lint` on a file holding only `not: a contract` must not
be accepted by `check_odcs_breaking.py` (`scripts/tests/test_check_odcs_breaking.py` pins the rule; re-observe the real
output, because the tests' sample reports are copies of what 1.2.12 printed). The announced next major (January 2027)
turns unknown-field warnings into errors.

## Retired

`scripts/check-odcs-contracts.sh --check-schema` (B157) checked only that each declared column exists, by hand. It
missed four finance date columns declared `varchar` that `datacontract test` caught on its first run (2026-12-28). It
now exits 2 and names `odcs_contract_test_job`.
