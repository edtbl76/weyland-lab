# Datasets hydration — silver → Tier-2 stores (data-store-mageddon)

The third `datasets_lib` factory. After the transform builds silver/gold (see
[datasets-lake.md](datasets-lake.md)), **`build_store_load_assets(cfg)`** reads the silver **Parquet**
from lakeFS and loads it into the Tier-2 stores the storage grid targets — one loader asset per store,
driven by **explicit per-store allowlists** on `DomainConfig`. A store gets a loader asset only when its
allowlist is non-empty, so the same factory call produces exactly the loaders a domain needs and nothing more.

```text
lakeFS  parquet/<dataset>/<file>.parquet   (silver)
        │
        │  build_store_load_assets(cfg)        ← reads cfg.<store>_allow
        ▼
   datasets_<domain>_<store>_load  (one asset per targeted store)
        │   batched: pyarrow iter_batches → pandas → store write
        ▼
   MySQL · (ClickHouse · Cassandra · CockroachDB · Mongo · Neo4j · OpenSearch · Qdrant · Weaviate · Feast …)
```

Three factories now ride one `DomainConfig`:
`build_transform_assets` → `build_asset_checks` → `build_store_load_assets`.

## Per-store discipline (the two standing calls)

Before building any store's loader, answer two questions (and gate on them):
1. **Where's the real data source?** — almost always the silver **Parquet** (`parquet/<dataset>/`). Loaders
   read Parquet, not raw, so they inherit the cleaning (name-normalize, null-coerce) and the quality checks.
2. **Is the store running?** — `kubectl -n data-mesh get deploy,sts | grep -i <store>`. Every store is always-on
   (KEDA was retired 2026-08-22), so load directly; a store that is not ready is a fault to fix first, not a
   scale-to-zero.

The loader asset `deps` on `datasets_<domain>_parquet`, so it runs after silver exists and the parquet
**`no_failures`** blocking check gates it — bad silver never hydrates.

**A load fails when any table fails (B273, 2026-12-20).** A loader records a dataset's failure as an `ERROR: ...`
entry and goes on, so every dataset is tried; then `_fail_on_errors` (`loaders.py`) fails the store's load asset,
naming the store, the count and each failed table, with the first error. Before this, an ERROR entry materialized
green (`no_failures` covers only the silver formats), which is how OpenSearch kept 23% of open_food_facts out
without a red run. It holds for every store in `_STORES`; `test_every_store_load_fails_when_any_table_errored`
covers each one, and a store added to `_STORES` without it fails `test_every_store_is_covered_by_the_fail_closed_test`.

## Completeness gate — run after EVERY store (not "it ran once")

A store is not done when the loader goes green once. Before marking a store complete, verify all seven —
and record the result (the gate exists to surface the gaps a single successful run hides):

| # | Check | How |
|---|---|---|
| 1 | **Loaded** — every target dataset present, row counts sane | `information_schema` counts vs the `<store>_allow` set |
| 2 | **Runnable** — a hydrate **job** (schedulable), not just a materializable asset | `define_asset_job` selecting the store loader |
| 3 | **Gated** — the parquet `no_failures` check gates the load (bad silver can't hydrate) | loader `deps` on `datasets_<domain>_parquet` |
| 4 | **Cataloged** — DataHub lineage silver → store | emit from the loader (or a native store source) |
| 5 | **Monitored** — store health + load-failure alert | Uptime Kuma monitor + Loki/Alertmanager rule |
| 6 | **Documented** — runbook + arch/hosts/api | this file + arch.md §7 + hosts.md/api.md |
| 7 | **Pushed** — code + manifests (GitOps) | git push; Argo for k8s manifests |

### MySQL — gate result (2026-07-01, punch-list closed → pending deploy+verify)
- ✅ **1 Loaded** — 32 tables, all 6 DBs.
- ✅ **2 Runnable** — `weyland_datasets_health_hydrate_job` (group `datasets_health_stores`; loaders live in
  their own group so the transform job never runs them).
- ✅ **3 Gated** — the loader `deps` on `datasets_health_parquet`; its blocking `no_failures` check gates hydration.
- ✅ **4 Cataloged** — `emit_mysql()` (platform `mysql`, schema from information_schema, lineage ← the
  `datasets.<db>` parquet silver) wired into the hourly `datahub_catalog_emit_job`.
- ~ **5 Monitored** — Loki **`WeylandDatasetHydrationFailure`** rule → Alertmanager → Telegram (catches even
  a single swallowed per-table failure). Store-*up* monitoring via Uptime Kuma is blocked by Kuma's LAN-DNS
  (can't resolve `*.svc.cluster.local`, see [[kuma-lan-dns-monitors]]); MySQL is always-on and **unmeshed since B219** (it is
  server-first, and a sidecar swallowed its greeting), so a proper up-monitor = a Prometheus `mysqld-exporter` (deferred —
  noted, not silently skipped).
- ✅ **6 Documented** — this runbook + arch.md §7 + hosts.md/api.md + `flow-datasets-lakehouse.md`.
- ▢ **7 Pushed** — pending (code + `k8s/loki/loki-rules-configmap.yaml`).

**MySQL closes the gate once deployed + verified** (hydrate job runs green as a job; DataHub shows the
mysql datasets + lineage; the alert rule loads). The one accepted gap is store-up monitoring (Kuma LAN-DNS
constraint) — a `mysqld-exporter` is the follow-up. Same 7-point gate applies to every store after.

## MySQL (store #1 — loaded; completeness punch-list open)

- **Deploy:** `mysql.data-mesh.svc:3306`, **always-on** (`deployment.apps/mysql`, no ScaledObject), user
  `weyland` / shared dev password. 6 databases pre-created, empty, matching the grid.
- **Targets (grid `MySQL=Y`):** `nhanes`, `big_five`, `who_gho`, `cdc_physical_activity`, `brfss`, `nhis`
  (health). USDA + Open Food Facts are `MySQL=N`; all music is `N`.
- **Mapping:** **dataset → database** (pre-created), **each parquet file → a table** (e.g. the `nhanes` DB
  gets `t_2017_2020_demo_j`, `t_2015_2016_bmx_i`, … one per XPT cycle file; `brfss` gets its per-file tables).
  Table names via `_sql_ident` (non-`[A-Za-z0-9_]` → `_`, digit-leading guard).
- **Write:** `pandas.to_sql` over a `mysql+pymysql://` SQLAlchemy engine per database; **batched**
  (pyarrow `iter_batches(50k)` → pandas → `to_sql(..., if_exists="replace"` on first batch then `"append")`)
  so big tables (brfss ~3M rows) stay memory-bounded. `to_sql` auto-creates the table from the Arrow→pandas schema.
- **Driver:** `SQLAlchemy` + `PyMySQL` (added to the user-code image's requirements).
- **Connection:** `MYSQL_HOST/PORT/USER/PASSWORD` env on the user-code deployment (`k8s/dagster/user-code.yaml`).
- **Asset:** `datasets_health_mysql_load` — materialize it (or run the future hydrate job) after the health
  transform is green.

## TimescaleDB (store #2 — WHO GHO hypertables, 2026-07-01)

- **Target (grid `TimescaleDB=Y`):** `who_gho` only. Last.fm is `Y` in the grid but **skipped** — its silver is
  lifetime user↔artist playcounts with no per-listen timestamps, so it isn't a time-series (only `signup_date`
  is temporal; forcing it in would be square-peg cruft). Recorded in the `timescale_allow` comment.
- **Loader:** `datasets_health_timescaledb_load` (the `timescale_allow={"who_gho": "TimeDim"}` arm of
  `build_store_load_assets`). Each WHO GHO indicator parquet → a **hypertable** in db `timeseries`, named
  `who_gho_<indicator>` (dataset-prefixed — TimescaleDB is one flat db). Time axis: a derived `ts` timestamptz
  = `TimeDim` (the year) → Jan 1; rows with no usable year are dropped (a hypertable's time column must be non-null).
  `to_sql` then `create_hypertable(..., migrate_data => TRUE, if_not_exists => TRUE)`.
- **Connection:** the existing `TIMESCALEDB_*` defaults (`timescaledb.data-mesh.svc:5432`, db `timeseries`,
  `weyland`/dev pw) — no new env. Runs in `weyland_datasets_health_hydrate_job` (same `datasets_health_stores` group).
- **Gate:** Loaded ✅ · Runnable ✅ · Gated ✅ (parquet dep) · Cataloged ✅ (`emit_timescaledb` scans all
  hypertables) · Monitored ✅ (rides the hydrate-failure Loki rule) · Documented ✅ · Pushed ▢.

## MongoDB (store #3 — document store, 2026-07-02)

- **Targets (grid `MongoDB=Y`):** `who_gho` (nested JSON) + `open_food_facts` (doc per product). **Plus aidlc-kb**
  (the methodology corpus — NOT a grid dataset; added because scanning it BY FRONTMATTER is a real consumer
  that the vector RAG (semantic) and Neo4j (relationships) don't serve).
- **Deploy:** **parked by default** (`replicas: 0` since B199, 2026-10-01; wake with `scripts/store-park.sh up <store>` before a hydrate) `mongo:8` (`mongodb.data-mesh.svc:27017`, `k8s/data-mesh/mongodb.yaml`), user
  `weyland`/dev-pw, **authSource `admin`** (root user lives there — omitting it is the classic auth trap).
- **Loaders:** two paths →
  - `datasets_health_mongodb_load` (the `mongo_allow` arm) — silver parquet → collection per file in db
    `datasets_health` (who_gho_*, open_food_facts). **Memory-safe**: the parquet is **downloaded to a temp
    file** (not `io.fetch`-into-RAM) and read in **20k-row batches** → `insert_many`. The naive whole-file +
    50k-dict-batch approach **OOMKilled** user-code at ~3.9M/4.5M OFF docs (exit 137); temp-file + smaller
    batch fixed it. OFF's silver comes from the streamed asset, so the loader deps on it via `streamed_parquet`.
  - `aidlc_kb_mongo` (in `aidlc_kb.py`, reuses `_read_minio_docs`/`_parse_frontmatter`) — corpus markdown →
    `aidlc_kb.entries`, frontmatter flattened to top-level queryable fields + body. Empty-read guard (won't
    drop the collection on a MinIO failure). Runs in `weyland_aidlc_kb_job`.
- **Prereqs:** `pymongo` (requirements) + `MONGO_*` env on user-code (defaults match, so it works pre-push).
- **Cataloged:** DataHub **native MongoDB source** (recipe scoped to `datasets_health`+`aidlc_kb`, schema
  inference by sampling) — root source, no parquet lineage (same as the MusicBrainz native source).
- **Gate:** Loaded ✅ (4.5M OFF + 8 who_gho + 511 aidlc-kb) · Runnable ✅ · Gated ✅ · Monitored ✅ (`MongodbDown`) ·
  Cataloged ✅ · Documented ✅ · Pushed ▢.

## CockroachDB (store #4 — distributed SQL, 2026-07-02)

- **Targets (grid `CockroachDB=Y`):** `brfss` + `nhis` (US health survey — "geo-partitioned" intent).
  **Single-node lab can't actually geo-partition** (needs a multi-node/region cluster) — this loads the tables
  + demonstrates the store + pg-wire + the built-in Admin UI; geo-partitioning is aspirational (not a data
  mismatch, the data fits).
- **Deploy:** single-node `cockroachdb/cockroach:v24.2.4` **insecure** (`start-single-node --insecure` — no
  TLS/auth, LAN + in-cluster only), **parked by default** (`replicas: 0` since B199, 2026-10-01; wake with `scripts/store-park.sh up <store>` before a hydrate) (`cockroachdb.data-mesh.svc:26257` SQL, `:8080` UI). Admin UI at
  **`cockroachdb.weyland.lab`** behind Keycloak forward-auth (the insecure UI has no login of its own, so
  forward-auth IS the gate). `k8s/data-mesh/cockroachdb.yaml`.
- **Loader:** `datasets_health_cockroachdb_load` (`cockroach_allow={brfss, nhis}`) — DB per dataset, table per
  file via `to_sql`, memory-safe temp-file read (BRFSS ~3M). **Dialect gotcha:** Cockroach is pg-*wire* but the
  plain SQLAlchemy postgres dialect **AssertionErrors parsing its version string** (`CockroachDB CCL v24…`) →
  use the **`cockroachdb://` dialect** (`sqlalchemy-cockroachdb`), not `postgresql+psycopg2://`.
- **Disk-stall guard gotcha (B123, fixed B273 2026-12-16):** the postStart hook sets
  `storage.max_sync_duration = '40s'` + `.fatal.enabled` on every start, because cluster settings live in the store
  and a rebuilt store comes up at the crash-prone 20s default. It must pass **one `-e` per `SET`**: two statements in
  one `-e` run as one transaction, which `SET CLUSTER SETTING` refuses, and the hook's best-effort `exit 0` hides
  that. Until B273 it failed on every start (live kept 40s only from the 2026-08-07 manual set). After any roll:
  `kubectl -n data-mesh exec deploy/cockroachdb -- cockroach sql --insecure -e "SHOW CLUSTER SETTING storage.max_sync_duration"`
  must print `00:00:40`.
- **Cataloged:** DataHub native source (platform `cockroachdb`), like the MusicBrainz/Mongo native sources.
- **Gate:** Loaded ✅ · Runnable ✅ · Gated ✅ · Monitored ✅ (`CockroachdbDown`) · Cataloged ✅ · Documented ✅ · Pushed ▢.

## Cassandra (store #9 — wide-column, 2026-07-02)

- **Targets (grid `Cassandra=Y`):** music `uci_year_prediction` + `lastfm` (~17M user↔artist playcounts);
  health `big_five` + `who_gho`. Keyspace per domain (`datasets_music`, `datasets_health`).
- **Deploy:** single-node `cassandra:5.0` **StatefulSet** (headless svc, PVC), **3G heap / 6Gi limit** — the
  heaviest Tier-2 store (a JVM). mother bumped 44→50Gi to fit it (RAM reclaimed by stopping the shelved
  `openclaw` VM — the Proxmox host was near-full, and a *stopped VM* releases its reservation; LXC caps aren't
  reservable). No auth (AllowAllAuthenticator). `k8s/data-mesh/cassandra.yaml`.
- **Loader:** `datasets_{music,health}_cassandra_load` (`cassandra_allow={dataset: partition_col}`) — table per
  file, prepared INSERT + `execute_concurrent`, temp-file streaming. **Query-first:** partition = a natural
  column + synthetic `row_id uuid` clustering (nothing collides).
- **Gotchas:** ① partition keys can't be null/empty (`Key may not be empty` fails the whole batch) → force the
  partition col to `text` + a `__UNKNOWN__` sentinel. ② wrong partition col → falls back to a row_id dump + logs
  the real columns (that's how lastfm's real key `user_id`, not `user`, surfaced). ③ the **headless** svc only
  has DNS when the pod is Ready — loading during a restart → `UnresolvableContactPoints: {}`; wait for `1/1`.
- **Cataloged:** DataHub native `cassandra` source (no auth; profiling table-level but **lastfm excluded** via
  `profile_pattern.deny` — a Cassandra `COUNT` is a full-partition scan). Weekly Sun 04:15 ([../schedules.md](../schedules.md)).
- **Gate:** Loaded ✅ · Runnable ✅ · Always-on ▢ (**parked by default since B199**; wake first) · Monitored ✅ (`CassandraDown`) · Cataloged ✅ · Documented ✅ · Pushed ▢.

## ClickHouse (store #10 — columnar OLAP, 2026-07-02)

- **Targets (grid `ClickHouse=Y`):** music `fma_tracks`, `uci_year_prediction`, `musicbrainz` (HF subset — NOT
  the full mirror), `lp_musiccaps_mc/mtt`, `audioset`; health `usda_fooddata`, `open_food_facts`. Db per domain.
- **Deploy:** single-node `clickhouse/clickhouse-server:26.8` (LTS; 24.8 until B272, 2026-12-22), ns `data-mesh`, always-on. **8Gi limit** (4Gi
  OOM'd the OFF ingest — 211 cols × 4.5M). `/play` web UI at `clickhouse.weyland.lab` (Keycloak forward-auth;
  loader + DataGrip use the in-cluster svc `:8123`/`:9000`). `k8s/data-mesh/clickhouse.yaml`.
- **Upgrade 24.8 -> 26.8 (B272, 2026-12-22)** — needed by Langfuse v4 (ClickHouse >= 25.12). A direct jump is
  supported for one server with downtime (the Deployment is `Recreate`). **There is no image-swap rollback:** 26.8 writes
  parts 24.8 cannot read (25.8 compact-part marks, 25.11/26.3 string serialization). Rolling back means 24.8 on an empty
  volume, then `scripts/langfuse-clickhouse-restore.sh` for Langfuse and a re-run of the `*_clickhouse_load` jobs for the
  dataset tables, so take a fresh `langfuse-clickhouse-backup` run just before. Proved first: the newest Langfuse backup
  restored into 26.8.59.11 under Langfuse 3.227.1 (`CLICKHOUSE_IMAGE=... scripts/pg-app-restore-rehearsal.sh langfuse`,
  `REHEARSAL OK ... traces=30062`). `config.d/weyland.xml` (ConfigMap `clickhouse-config`) turns off the crash reports
  25.5 started sending to the internet and gives the system logs a 30-day TTL (they had none and had reached ~12 GB).
  Behaviour that changed under clients, reviewed and none expected to matter here: `async_insert` on by default (26.3),
  `max_insert_threads` auto (26.8), `best_effort` DateTime parsing (26.5), SQL-standard `NOT` precedence (26.3),
  NULL-ignoring `greatest`/`least` (24.12). Needs AVX2 (26.6); mother's CPU has it. **Confirmed after the upgrade
  (2026-12-22):** all 70 tables kept their row counts; `system.query_log` showed no client errors in 3 hours (Langfuse
  3.227.1 and 4.82.0, the migrate tool, the backup jobs); the loader's `s3()` read of the lakeFS parquet with explicit
  credentials returned the same rows as the loaded tables (`audioset_test` 17,141, `audioset_train` 18,683); and
  Superset's `clickhousedb` connection queried 26.8.59.11 (61 dataset tables).
- **Loader:** `datasets_{music,health}_clickhouse_load` (`clickhouse_allow`) — **native `s3()` ingest**: ClickHouse
  reads the silver parquet straight from the **lakeFS S3 gateway** (`CREATE TABLE … MergeTree ORDER BY tuple() AS
  SELECT * FROM s3(url, key, secret, 'Parquet')`), schema inferred, columnar-fast (`food_nutrient` 26.8M in
  seconds — the anti-Cassandra). No Python row loop.
- **Gotchas:** ① wide-table ingests are memory-heavy → bump the container (OFF needed 8Gi). ② all-null parquet
  columns break schema inference (`Unsupported Parquet type 'null'`) → the loader sets
  `input_format_parquet_skip_columns_with_unsupported_types_in_schema_inference = 1` (drops the empty column,
  lossless). ③ **DataHub's clickhouse-sqlalchemy CANNOT do no-auth** — it sends an empty password that a
  `no_password` user rejects (516) → `default` was given a password via a `users.d` **Secret** (`replace="replace"`
  to override the base), loader reads `CLICKHOUSE_PASSWORD`. ④ IntelliJ/DataGrip throws `[08000] databaseTerm/
  session_id` → **add** `databaseTerm=schema` in Advanced (don't remove it, don't downgrade the driver). ⑤ DataHub
  recipe: HTTP `:8123`, `password` set, `database_pattern` allow the two dbs (profiling cheap — columnar counts).
- **Cataloged:** DataHub native `clickhouse` source. Weekly Sun 04:30 ([../schedules.md](../schedules.md)).
- **fma_tracks fixed (2026-07-03):** its silver was corrupt (the FMA land read a single-header `tracks.csv` with
  `header=[0,1]`, baking row-0 data into the column names) → the ClickHouse table was junk. Root-caused + fixed
  at the land (`header=0`), re-transformed, and **reloaded clean** (109,727 rows, native s3()).
- **Gate:** Loaded ✅ · Runnable ✅ · Always-on ✅ · Monitored ✅ (`ClickhouseDown`) · Cataloged ✅ · Documented ✅ · Pushed ▢.

## Neo4j (store #11 — GRAPH, B1 2026-07-03)

- **Targets (grid `Neo4j=Y`):** the relationship-shaped MUSIC sets only — `fma_genres` (genre tree), `lastfm`
  (user↔artist plays), `fma_tracks` (track↔artist/album/genre), `audioset` (clip↔labels). musicbrainz → N (flat
  mbid dictionary, no edges); UCI/Big Five dropped (grid said "graph" but the data has no relationships).
- **Deploy:** the existing always-on neo4j (ns `weyland`, +APOC/GDS) — the RAG/AIDLC graph host, now ALSO the
  dataset graph store. Bumped **2G heap / 2G pagecache / 5Gi** for the ~14M-edge lastfm load. Stays MESHED via a
  `neo4j-bolt` DestinationRule (TCP keepalive). `k8s/neo4j.yaml`.
- **Loader:** `datasets_music_neo4j_load` (`neo4j_allow = {dataset: GraphSpec}`). A GraphSpec declares
  `nodes[] + edges[]` from parquet columns; loader creates a uniqueness constraint per key, clean-rebuilds only
  its `clear_labels`, then batches nodes MERGE + edges MATCH…CREATE. Model: [../diagrams/graph-music-model.md](../diagrams/graph-music-model.md).
- **Gotchas:** ① **CREATE not MERGE for edges** — MERGE-rel into a supernode (radiohead ~40k listeners) is
  O(degree) → never finishes; silver has unique pairs so CREATE is safe. ② **key-size guard** — a 120KB garbage
  artist_name blew the RANGE index → keys >1000 chars skipped. ③ **Bolt half-open stall** — one long-lived Bolt
  connection through the Istio sidecar half-closes mid-load → driver hangs forever (both pods idle, no txn); fix
  = the DestinationRule keepalive + per-batch auto-retried `execute_write` (do NOT pull neo4j from the mesh). ④
  **shared labels** — `:Artist`/`:Genre` span datasets → `clear_labels` omits them so a fma_tracks reload can't
  wipe lastfm's PLAYS, and (B273, 2026-12-16) lastfm clears only `:User`, since it loads AFTER fma_tracks and
  clearing `:Artist` wiped every `BY` edge. A label only one spec makes is cleared by it (audioset clears `:Label`,
  which once kept 1,695 orphans from an old comma-splitting parser). Three rules hold every spec to this:
  `services/weyland-dagster/tests/test_neo4j_specs.py`. ⑤ **multi-value cols** — `dst_list` (audioset human_labels) / `dst_list_key` (fma_tracks
  track_genres list-of-dicts → genre_id, int-coerced to match the tree).
- **Load ONE dataset** (without re-clearing lastfm's 13.85M): call `loaders._load_dataset_to_neo4j(...)` directly
  in the dagster-user-code pod — materializing the whole asset re-does every dataset.
- **Cataloged:** N/A — DataHub has no native source for an arbitrary node/edge model. Browse via Neo4j Browser /
  NeoDash; importable favorites + dashboard in [../query/](../query/neo4j.md).
- **Gate:** Loaded ✅ · Runnable ✅ · Always-on ✅ · Monitored ✅ (neo4j liveness) · Cataloged N/A · Documented ✅ · Pushed ▢.

## Qdrant + Weaviate (stores #12/#13 — VECTOR, B1 2026-07-03)

- **Targets (grid `Qdrant=Y` = `Weaviate=Y` — identical sets):** audio-feature + text sets — fma_features,
  fma_echonest, uci, spotify_tracks, gtzan, lp_musiccaps_mc/mtt, audioset (music) + big_five (health). fma_tracks
  DROPPED (metadata not features — sound-sim is fma_features/echonest via track_id); open_food_facts DONE via B78 (4.5M → capped 200k, bge-small text on product_name+brands+categories_en).
- **Deploy:** the existing always-on Qdrant + Weaviate (the RAG backends, ns `weyland`). No new deploy.
- **Loader:** `datasets_{d}_qdrant_load` + `datasets_{d}_weaviate_load` (`vector_allow = {dataset: vector_spec}`).
  A **shared `_build_vectors`** builds each dataset's vectors ONCE — numeric specs assemble feature cols
  **z-scored** (raw scales differ wildly → cosine meaningless otherwise); text specs concat cols + embed with
  **bge-small** (384-d, the RAG's model) — then each backend's arm upserts (Qdrant collection / Weaviate class
  per dataset; dims differ → separate spaces). SEPARATE assets (not one) → independent rerun; the double
  vectorize is negligible at these sizes. Env (`QDRANT_*`/`WEAVIATE_*`) already on the pod.
- **gtzan land fix (prereq):** its silver was `(label, genre)` only — the old land skipped the audio column.
  Rewrote it to **decode the clips + extract librosa features** (chroma/mfcc/spectral/zcr/tempo mean+var, ~53-d).
  Gotcha: HF `datasets` Audio decode now demands the heavy `torchcodec`/torch → use `Audio(decode=False)` +
  soundfile instead. (librosa + soundfile added to requirements.)
- **Gotchas:** ① point ids are sequential ints (Qdrant) / auto-UUIDs (Weaviate) — the real id is payload
  `row_id`. ② BYO vectors (Weaviate `Vectorizer.none()`) — search by vector/object, not raw text; embed text
  queries with bge yourself. ③ payloads stringified (JSON/GraphQL-safe). ④ genre-NN on the tiny 443-clip gtzan is
  fuzzy (disco↔hiphop↔reggae rhythmic confusion — normal for feature-NN, not a bug).
- **Cataloged:** `emit_qdrant`/`emit_weaviate` iterate ALL collections, but were **extended** (2026-07-04) to
  detect the `datasets_*` ones and label them as dataset vector stores with lineage ← their loader
  (`datasets_<dom>_<backend>_load`) instead of the RAG `qdrant_write`/`weaviate_write`. Runs in the 6h
  `datahub_catalog_emit_job`. Queries: [../query/qdrant.md](../query/qdrant.md) · [../query/weaviate.md](../query/weaviate.md).
- **Gate:** Loaded ✅ (9 collections/classes each) · Runnable ✅ · Always-on ✅ · Monitored ✅ · Cataloged ✅ · Documented ✅ · Pushed ▢.

## LanceDB (embedded vector store + viewer, 2026-07-05)

- **What:** a THIRD vector backend reusing `_build_vectors` + the same specs — but **embedded** (no server),
  **Lance-native**, on the **lakeFS S3 gateway** (`datasets_<dom>_lancedb_load`; `_lancedb_connect` opens
  `s3://<repo>/main/lancedb` via object_store S3 opts + LAKEFS creds). ANN index when ≥2000 rows; else exact.
  Distinct value = object-storage-native / larger-than-memory (the natural OFF home).
- **Query:** in-process — `scripts/lancedb_query.py` + [../query/lancedb.md](../query/lancedb.md) (no server/port).
- **Catalog:** `emit_lancedb` custom emitter (platform `lancedb`) in the nightly (00:35) `datahub_catalog_emit_job`.
- **UI — Lance Data Viewer** (`lancedb.weyland.lab`, forward-auth): the viewer is **filesystem-only** (mounts
  `/data`, no S3), so a job **`mc mirror`s** the tables from lakeFS → a `lancedb-viewer-data` PVC it reads RO.
  lakeFS stays source of truth. `k8s/data-mesh/lancedb-viewer.yaml`. Pin the viewer image tag to the Lance
  format version our `lancedb` writes (started `lancedb-0.33.0`).
- **Event-sync:** a Dagster **multi-asset sensor** (`lancedb_sync_sensor`) fires the mirror **Job** (from the
  `lancedb-sync` CronJob template, via cross-namespace RBAC `lancedb-sync-rbac.yaml`) whenever a `lancedb_load`
  materializes — no polling. 6h CronJob = backstop.
- **Gotcha:** the sync runs in `data-mesh` but `lakefs-creds` lives in `weyland` → copied into `data-mesh`
  **imperatively** (not in git); recreate on a data-mesh rebuild. See [[datahub-ingestion-secrets-durable]] class.
- **Gate:** Loaded ✅ · Queryable ✅ · Cataloged ✅ · Browsable ✅ (viewer) · Auto-synced ✅ (sensor) · Pushed ▢.

## Vector-store observability & quality (B78, 2026-08-31)

The three vector backends now have both a quality gate and a dashboard:

- **Quality checks** — `build_vector_checks` (`datasets_lib/checks.py`) adds a blocking `@asset_check`
  (`vectors_present_and_nondegenerate`) on each `datasets_{d}_{qdrant,weaviate,lancedb}_load` asset. It
  queries the store DIRECTLY (never the loader's self-reported count — the class that hid Weaviate's
  silent drop) and fails if any collection is empty, wrong-dim, degenerate (all-identical vectors), or
  unqueryable. Runs with every hydration.
- **Dashboard** — Grafana **"Vector Stores"** (`k8s/monitoring/vector-stores-grafana-dashboard.yaml`,
  uid `vector-stores`): Qdrant `collection_points{id}` + memory + REST latency; Weaviate
  `object_count{class_name}` + index size + batch latency; LanceDB from the exporter below.
- **LanceDB exporter** — LanceDB is embedded (no `/metrics`), so `lancedb-exporter` (a small pod on the
  weyland-dagster image, `k8s/monitoring/lancedb-exporter.yaml`) polls the lakeFS repos and exposes
  `lancedb_table_rows{repo,table}` / `lancedb_tables` / `lancedb_repo_up`, scraped by a ServiceMonitor.
  Its tag is bumped in **lockstep** with the dagster image (in `images.tsv`) so it never fails the ship's
  FR1.5 gate. Registered in `applications.yaml` (pure-compute).
- **Alerts** — `k8s/monitoring/vector-stores-alerts.yaml`: `LancedbExporterDown` (exporter unscrapable)
  and `LancedbRepoUnreachable` (a lakeFS repo unreadable).

## Feast (feature store, B1.8, 2026-07-05)

- **What:** a feature store — same feature *defined once*, served online (low-latency by entity key, Valkey) +
  offline (point-in-time training retrieval, Postgres), with a Postgres registry. A NEW access pattern, not a
  data copy (vector=similarity, OLAP=aggregate, Feast=point-serving-by-key + leakage-free training).
- **Views (2, honest cut from the grid's 14):** `track_audio_features` (entity `track`, spotify 11 audio
  features — static/serving half) + `state_health_risk` (entity `state`, BRFSS diabetes/asthma/COPD/depression
  crude-prevalence % per year — time-varying/point-in-time half). Dropped the rest (static matrices = redundant
  KV; per-respondent sets = no time entity). One real measure per condition (NOT a mean of heterogeneous
  Data_value — that'd be nonsense).
- **Stores:** registry + offline = Postgres `feast` DB; online = **Valkey**. Repo = `services/weyland-dagster/
  feast_repo/` (`feature_store.yaml` + `definitions.py`, baked into the image via the Dockerfile COPY).
- **Build:** `scripts/feast_setup.py` (dagster pod) — ensure `feast` DB → shape silver → offline tables →
  `feast apply` → `feast materialize-incremental`. Re-run after silver changes.
- **Serve:** `feast-server` (`k8s/data-mesh/feast-server.yaml`) — `feast serve` REST :6566 at `feast.weyland.lab`
  (NO forward-auth — API not browser; `/docs` = auto Swagger). **Slim feast image** (`Dockerfile.feast` — NOT
  the fat dagster one; it OOM'd). In **data-mesh** (istio-injected → MESHED → mTLS to STRICT weyland-postgres;
  unmeshed = ECONNRESET). `holdApplicationUntilProxyStarts` (feast serve one-shot-connects at startup → must not
  race Envoy). psycopg3 needs `sslmode=disable`.
- **Gotcha:** the sync/serve needs `dagster-postgres-secret` in data-mesh — **copied imperatively** (not in git);
  recreate on a data-mesh rebuild (`kubectl get secret dagster-postgres-secret -n weyland -o yaml | sed
  's/namespace: weyland/namespace: data-mesh/' | kubectl apply -f -`). Same class as [[datahub-ingestion-secrets-durable]].
- **Query:** [../query/feast.md](../query/feast.md) (REST curl + SDK + point-in-time). Cataloged: N/A (no native
  DataHub source; a custom emit is possible but not built).
- **Gate:** Online-serving ✅ (SDK+REST) · Point-in-time ✅ · Registry ✅ · Meshed ✅ · UI (Swagger `/docs`) ✅ · Pushed ▢.

## Rebuild rehearsal (B273, docs/dr.md row "Reproducible stores")

A hydrated store is restored by re-running its loaders, so the proof is a rebuild from EMPTY, compared with live:

```bash
bash /home/edwardmangini/IdeaProjects/weyland/scripts/store-rehydrate-rehearsal.sh mysql          # REHEARSAL OK mysql MATCH tables=34 rows=7338681
bash /home/edwardmangini/IdeaProjects/weyland/scripts/store-rehydrate-rehearsal.sh mysql --break  # must FAIL: silver from a branch that does not exist
bash /home/edwardmangini/IdeaProjects/weyland/scripts/store-rehydrate-rehearsal.sh timescaledb    # likewise; any store in the table below
```

Re-load one store on LIVE (its `datasets_<domain>_<store>_load` asset in each named domain's hydrate job, so each run
shows in Dagster), here Neo4j's two domains:

```
kubectl exec -n weyland deploy/dagster-user-code -- python3 -c "import json,sys,urllib.request;q='mutation(\$p:ExecutionParams'+chr(33)+'){launchRun(executionParams:\$p){__typename ... on LaunchRunSuccess{run{runId status}} ... on PythonError{message}}}';s=sys.argv[1];[print(d,json.load(urllib.request.urlopen(urllib.request.Request('http://dagster-webserver.weyland.svc.cluster.local:3000/graphql',data=json.dumps({'query':q,'variables':{'p':{'selector':{'repositoryLocationName':'weyland_pipeline','repositoryName':'__repository__','jobName':'weyland_datasets_'+d+'_hydrate_job','assetSelection':[{'path':['datasets_'+d+'_'+s+'_load']}]},'runConfigData':{}}}}).encode(),headers={'Content-Type':'application/json'})))['data']['launchRun']) for d in sys.argv[2:]]" neo4j finance music
```

`store_counts.py plan <store>` names the domains (its `assets:` line).

The loader container materializes live's load assets ONE AT A TIME, as live runs them (each domain's hydrate job is
its own run): selected together, Dagster's executor ran all four Qdrant loads at once, and their embeddings killed the
8Gi loader (exit 137). A domain with no lakeFS repository has nothing to restore from: `plan` leaves its loads out
and says so (`skipped: datasets_kindle_qdrant_load (no lakeFS repository kindle: nothing to restore)` in the verdict;
B165's kindle, parked, never landed). A domain whose repository exists and fails still FAILs. While a rehearsal runs,
its ConfigMap and NetworkPolicy are `generated` rows of [../cluster-bootstrap.md](../cluster-bootstrap.md), so the
`cluster-bootstrap` CI step does not flag them (CI #851/#852 did, before the rows).

For Neo4j, `plan` names a SCOPE instead of datasets: every node label and relationship type the live GraphSpecs make
(`label:<L>`, `rel:<R>`), because live Neo4j also holds graphs these loaders never build (RAG chunks, AIDLC stages).
The sidecar runs without live's `NEO4J_PLUGINS`: the image downloads APOC and GDS at start, the pod reaches lakeFS
only, and the loaders are plain Cypher.

One throwaway pod on mother in namespace `weyland`: the live store image (by digest) runs EMPTY as a sidecar on
127.0.0.1, and the live Dagster user-code image (by digest) materializes every `datasets_*_<store>_load` asset that
live's own code names (`store_counts.py plan`, asked in the live pod), with the store address pointed at the sidecar.
A NetworkPolicy lets the pod reach lakeFS and DNS only. Then every table of those datasets is counted with `COUNT(*)`,
in the pod and, read-only, in the live user-code pod against live; PASS when every table matches and the load
succeeded. The counts decide, not the run's status: a loader records a failed table as `ERROR: ...` and still
succeeds. The loader's full log stays at `~/.cache/weyland/store-rehydrate-rehearsal/<store>.log` (`<store>-break.log` for `--break`). Exit 0 OK,
1 FAIL, 2 NOT A PASS. Tests: `scripts/tests/store-rehydrate-rehearsal.bats`, `test_store_counts.py`.

| Store | Rebuilt | Time | Result |
|---|---|---|---|
| MySQL | 2026-12-15: finance + health, 34 tables, 7,338,681 rows, every table equal to live; `--break` FAILs | 5 min load | proven |
| TimescaleDB | 2026-12-16: finance + health, 10 tables, 663,930 rows, every table equal to live; `--break` FAILs. Found first: live's PGDATA was not on its volume, so every restart wiped the store ([timescaledb.md](timescaledb.md) § Gotchas 5); fixed, live rehydrated, then compared | 4 min load | proven |
| MongoDB | 2026-12-16: finance + health, 11 collections, 4,704,201 docs (Open Food Facts 4,532,765), every collection equal to live; `--break` FAILs | not recorded (the --break run overwrote its log; fixed) | proven |
| CockroachDB | 2026-12-16: finance + health, 11 tables in 4 databases, 6,953,257 rows (BRFSS 6.8M), every table equal to live; `--break` FAILs. Found first: live's B123 disk-stall guard never applied (§ CockroachDB, disk-stall guard gotcha); fixed | 10 min load | proven |
| Cassandra | 2026-12-16: finance + health + music, 12 tables in 3 keyspaces, 15,008,158 rows (Last.fm 13,850,094), every table equal to live; `--break` FAILs | 41 min load | proven |
| ClickHouse | 2026-12-16: finance + health + music, 61 tables in 3 databases, 41,641,174 rows, every table equal to live; `--break` FAILs | 3 min load (the server ingests the parquet itself) | proven |
| Neo4j | 2026-12-16 first run: every count equal to live but `:Label` (527 rebuilt, 2,222 live: 1,695 live orphans). The REBUILD was right: two loader defects (above, § Neo4j ④) fixed in the specs, shipped (git-34ecaacc) and live re-loaded. 2026-12-17: 18 labels and relationship types, 15,060,290 nodes and relationships, all equal to live. `--break` FAILs | 41 min load | proven |
| Qdrant | 2026-12-16: finance + health + music, 11 collections, 1,046,648 points, every collection equal to live; kindle skipped (no lakeFS repository); `--break` FAILs. The first run was killed (exit 137): all four loads ran at once and their embeddings outgrew the loader | 33 min load | proven |
| Weaviate | 2026-12-17 first run: every class loaded, then the copy was OOMKilled 7 times under live's 3Gi limit and could not be counted. Live set no `GOMEMLIMIT`, so the Go runtime never collected harder near the limit: a rebuild of live would have died the same way. Fixed: `GOMEMLIMIT=2700MiB` (about 88% of 3Gi, Weaviate's 80-90%) in `k8s/weaviate.yaml`, mirrored by the rehearsal, a bats test holding the two equal. 2026-12-19 re-run: no restart, every class equal to live but open_food_facts (rebuilt 200,000, live 195,792: the 2026-08-31 batch drop, never re-loaded). The REBUILD was right: live's health load re-run (200,000 landed), then 11 classes, 1,046,648 objects, all equal to live; kindle skipped (no lakeFS repository); `--break` FAILs | about 50 min load | proven |
| OpenSearch | 2026-12-19: health + music, 15 indices, 4,420,174 docs, every index equal to live; the copy never restarted. Equal, and both wrong: open_food_facts held 3,472,650 of its 4,532,765 silver rows. The 1,060,115 missing rows carry "" in a column OpenSearch auto-mapped as `date` (`last_image_datetime`: no product image, and 195 `last_updated_datetime`), each rejected `cannot parse empty date`, and `_bulk_index` (`raise_on_error=False`) threw the errors away. Fixed in `store_docs.py`: "" is sent as an absent field, a rejected doc is an ERROR naming the count and reason, and the load fails when any index errored (a store load's ERROR entry alone materialized green; now every store, see § Per-store discipline). Shipped (git-05f1a436), live's health load re-run (open_food_facts 4,532,765), then 2026-12-20: 15 indices, 5,480,289 docs, all equal to live; `--break` FAILs | 33 min load | proven |

The MySQL sidecar takes live's `mysql-bootstrap` grant through `/docker-entrypoint-initdb.d`, not `--init-file`: on
an empty data directory the init file runs before the `weyland` user exists (error 1410), and `mysqladmin ping`
reports the server alive while it still refuses that user, so the sidecar's probe is a real login.

The TimescaleDB sidecar sets `PGDATA` under its volume, as live now does: the `timescaledb-ha` image's default data
directory is not the volume. Its probe is a real login over TCP, which initdb's temporary server (socket only) cannot
answer. Counts cover the tables named `<dataset>` or `<dataset>_<file>` only, never the metric tables
(`eval_scores_ts`, ...) beside them in the one `timeseries` database.

The MongoDB sidecar's probe is an authenticated `listDatabases` (a bare ping answers before the init user exists).
Counts cover the `datasets_<domain>` databases only, never `aidlc_kb`. The counters connect with each store's own
client library: the rehearsal pod runs `store_counts.py` from `/rehearsal`, where `weyland_pipeline` is not importable
(the first MongoDB run loaded every collection, then could not count; a test now pins it).

The CockroachDB sidecar runs live's `start-single-node --insecure` with both the SQL and the Admin UI on 127.0.0.1
(the UI has no login of its own), and live's disk-stall guard in `postStart`, one `-e` per `SET`. Counts read
`pg_database` first (listing a missing database's tables raises `InvalidCatalogName`) and then every `public` table
of each dataset's database.

The Cassandra sidecar runs live's 3G heap with listen, RPC and seed addresses on 127.0.0.1; its probe is a CQL query
(`nodetool status` reports `UN` before the native port answers). Counts are per token range, 256 per table, each a
`COUNT(*)` between two tokens of the table's own partition key: one `COUNT(*)` over Last.fm's 17M rows outlasts
Cassandra's read timeout (live counts in 44 s this way).

The ClickHouse SERVER reads silver from lakeFS (the `s3()` table function), so in the rehearsal the sidecar makes the
lakeFS calls, which the pod's policy allows. Live's users file is a `data-mesh` Secret holding only the `default`
user's password, networks, profile and quota; the sidecar gets the same from the image's entrypoint
(`CLICKHOUSE_PASSWORD`, from the secret the loader already uses), so no secret is copied across namespaces. It runs
`-- --listen_host=127.0.0.1` (checked: every listening socket on 127.0.0.1), and its probe is a signed-in query.

## Store roadmap (the grid's Tier-2 targets)

| Store | Deployed? | Loader | Grid targets (datasets) |
|---|---|---|---|
| **MySQL** | ✅ always-on | ✅ **done** | health: nhanes, big_five, who_gho, cdc_physical_activity, brfss, nhis |
| TimescaleDB | ✅ | ✅ **done** | who_gho (country/year → 8 hypertables). Last.fm **skipped** — its silver is lifetime playcounts, no per-listen timestamps (not a real time-series) |
| **Neo4j** | ✅ always-on | ✅ **done** | GRAPH (music): fma_genres tree · lastfm ~13.85M PLAYS · fma_tracks (BY/ON/IN_GENRE) · audioset (HAS_LABEL). musicbrainz/uci/big_five → N (flat, no edges) |
| OpenSearch | ✅ (RAG) | ▢ | search: fma_tracks, uci, musicbrainz, lp_musiccaps_*, audioset, usda, open_food_facts |
| **Qdrant + Weaviate** | ✅ always-on | ✅ **done** | VECTOR (9 each, one build → both): fma_features/echonest/uci/spotify/gtzan (z-scored audio features) · lp_musiccaps×2/audioset (bge text) · big_five (OCEAN). fma_tracks dropped · **open_food_facts DONE (B78 2026-08-31): Qdrant 200,000 / Weaviate 200,000 (195,792 until the 2026-12-19 re-load), dim 384** |
| **LanceDB** | ✅ embedded | ✅ **done** | embedded/Lance-native vectors on lakeFS (same 9 sets + **open_food_facts 200,000, B78**); in-process query, `emit_lancedb`, Lance Data Viewer UI + event-sync sensor |
| **Feast** | ✅ data-mesh | ✅ **done** | feature store — online (Valkey) + point-in-time (Postgres); 2 views (spotify audio / brfss prevalence); feast-server REST at feast.weyland.lab + Swagger |
| ClickHouse | ✅ always-on | ✅ **done** | music: fma_tracks, uci, musicbrainz-subset, lp_musiccaps, audioset · health: usda, open_food_facts (native s3() ingest) |
| Cassandra | ▢ parked (B199) — wake first | ✅ **done** | music: uci, lastfm (~17M, by user_id) · health: big_five, who_gho |
| CockroachDB | ▢ parked (B199) — wake first | ✅ **done** | brfss (6 tables, ~3M rows) + nhis — db per dataset, pg-wire |
| MongoDB | ▢ parked (B199) — wake first | ✅ **done** | who_gho (8 collections) + open_food_facts (4.5M docs) + aidlc-kb (511 frontmatter docs) |
| Feast | ▢ deploy first | ▢ | feature store (audio/health features) |

Each new store = a `<store>_allow` field on `DomainConfig` + a `_Store` row in `loaders._STORES` (asset name,
description, run function, metadata keys) + its writer in a `datasets_lib/store_*.py` module + (if not deployed)
standing up the store first. Full per-dataset targets in [data-pipeline-flows.md](../data-pipeline-flows.md).

## Deploy

The loader is in the user-code image **and** adds Python deps (`SQLAlchemy`, `PyMySQL`) — so rebuild the
image (the `:local` procedure in [validation/test-commands.md](../validation/test-commands.md)) and **push
`k8s/dagster/user-code.yaml`** (the new `MYSQL_*` env) so Argo rolls the deployment.

```bash
# verify load (in-pod) — table counts per MySQL database after running datasets_health_mysql_load
kubectl -n data-mesh exec deploy/mysql -- sh -c 'mysql -uweyland -pweyland_dev_password -e "SELECT table_schema db, COUNT(*) tables FROM information_schema.tables WHERE table_schema IN (\"nhanes\",\"big_five\",\"who_gho\",\"cdc_physical_activity\",\"brfss\",\"nhis\") GROUP BY table_schema;"' 2>/dev/null
```

## Status (2026-07-01)

- ✅ **MySQL — LOADED + verified** (completeness punch-list open: job, DataHub lineage, monitoring — see the
  completeness gate above). `datasets_health_mysql_load` hydrated all 6 DBs: **32 tables** (nhanes 13,
  who_gho 8, brfss 6, nhis 3, cdc 1, big_five 1). Proved the full vertical: land → silver → quality checks →
  hydration. Two fixes surfaced and were made at the right layers: **big_five's TSV** (fixed at *land* —
  `data.csv` is tab-separated → convert to comma-CSV; flowed through every format + store for free) and the
  **`to_sql` insert method** (`method="multi"` compiles chunksize×columns bind params → hung on big_five's
  57 columns → switched to the default `executemany`). `RefreshConfig.force` was wired into big_five for a
  wipe-free re-land.
- ▢ Remaining stores per the roadmap table. Deploy-gated ones (ClickHouse/Cassandra/CockroachDB/Mongo/Feast)
  need standing up before their loader.
- ▢ Quality gate wiring (B77 native checks already gate via the parquet dep; GE → DataHub Assertions = later).
