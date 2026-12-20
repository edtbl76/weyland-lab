"""Which loaders rebuild a store, how many rows it holds, and does a rebuild match live? (B273 / EMA-380,
docs/dr.md row "Reproducible stores").

`plan` and `counts` run INSIDE the Dagster user-code image (the live pod for live's counts, the rehearsal pod for the
rebuilt store's): they ask the loader code itself which assets and datasets a store gets, and count with the store
address the environment names (MYSQL_HOST ...). `compare` runs anywhere. Counts are exact (COUNT(*)), per table: a
loader can record a table as "ERROR: ..." and still succeed, so the run's status proves nothing.

    store_counts.py plan <store>                 assets: a,b / datasets: x y     (exit 2: no loader for it)
                                                 (Neo4j: datasets: label:<L> ... rel:<R> ..., see scope)
                                                 skipped: <asset> (...) per domain with no lakeFS repository
    store_counts.py counts <store> <dataset>...  counts: db.table=n ...          (exit 2: the store refused)
    store_counts.py compare <live> <rebuilt>     MATCH / DIFF lines              (0 match, 1 differ, 2 not a pass)
"""
import glob
import importlib
import os
import sys


def plan(store, cfgs, stores):
    """(loader assets, datasets) every domain loads into `store` (a _STORES `asset` name such as "mysql")."""
    assets, datasets = [], set()
    for s in stores:
        if s.asset != store:
            continue
        for cfg in sorted(cfgs, key=lambda c: c.domain):
            allow = s.allow(cfg)
            if allow:
                assets.append(f"datasets_{cfg.domain}_{s.asset}_load")
                datasets.update(allow)
    return assets, sorted(datasets)


def _graph_tokens(spec):
    labels = {nd["label"] for nd in spec.get("nodes", [])}
    for ed in spec.get("edges", []):
        labels |= {ed["src"][0], ed["dst"][0]}
    return {f"label:{x}" for x in labels} | {f"rel:{ed['rel']}" for ed in spec.get("edges", [])}


def scope(store, cfgs, stores):
    """What `counts` counts for `store`: its datasets, or for Neo4j (a graph per spec, beside graphs other pipelines
    build) every node label and relationship type the live specs make, as label:<L> and rel:<R>."""
    if store != "neo4j":
        return plan(store, cfgs, stores)[1]
    tokens = set()
    for s in stores:
        if s.asset == store:
            for cfg in cfgs:
                for spec in s.allow(cfg).values():
                    tokens |= _graph_tokens(spec)
    return sorted(tokens)


def split_by_repo(cfgs, repos, store, stores):
    """(domains whose lakeFS repository exists, `skipped` lines for the loads of the rest): a domain with no repository
    has nothing to restore from, so its load is left out OUT LOUD, never silently (owner 2026-12-16, B165's kindle)."""
    present = [c for c in cfgs if c.repo in set(repos)]
    missing = [c for c in cfgs if c.repo not in set(repos)]
    skipped = [f"{a} (no lakeFS repository {c.repo}: nothing to restore)"
               for c in sorted(missing, key=lambda c: c.domain) for a in plan(store, [c], stores)[0]]
    return present, skipped


def _lakefs_repos():
    """Every lakeFS repository's id, from the live pod's own lakeFS address and keys; raises when lakeFS will not say."""
    import base64
    import json
    import urllib.request
    endpoint = os.environ["LAKEFS_ENDPOINT"].rstrip("/")   # the pod's own; none set is no plan, never a guessed address
    auth = base64.b64encode(f"{os.environ['LAKEFS_ACCESS_KEY_ID']}:{os.environ['LAKEFS_SECRET_ACCESS_KEY']}".encode())
    req = urllib.request.Request(f"{endpoint}/api/v1/repositories?amount=1000",
                                 headers={"Authorization": "Basic " + auth.decode()})
    with urllib.request.urlopen(req, timeout=30) as resp:   # nosec B310: the configured lakeFS endpoint
        return [r["id"] for r in json.load(resp)["results"]]


def _loader_code():
    """The four DomainConfig objects and the factory's store list, from the image's own code."""
    from weyland_pipeline.assets.datasets_lib.config import DomainConfig
    from weyland_pipeline.assets.datasets_lib.loaders import _STORES
    import weyland_pipeline.assets as pkg
    cfgs = []
    for path in sorted(glob.glob(os.path.join(os.path.dirname(pkg.__file__), "datasets_*_transform.py"))):
        mod = importlib.import_module(f"weyland_pipeline.assets.{os.path.basename(path)[:-3]}")
        cfgs += [v for v in vars(mod).values() if isinstance(v, DomainConfig)]
    return cfgs, _STORES


def mysql_counts(datasets, cur):
    """{db.table: rows} for every table of every dataset database; a database with no tables counts as {db: 0}."""
    out = {}
    for db in datasets:
        cur.execute(f"SHOW TABLES FROM `{db}`")
        tables = [r[0] for r in cur.fetchall()]
        if not tables:
            out[db] = 0
        for t in tables:
            cur.execute(f"SELECT COUNT(*) FROM `{db}`.`{t}`")
            out[f"{db}.{t}"] = int(cur.fetchone()[0])
    return out


def _mysql_cursor():
    import pymysql
    conn = pymysql.connect(host=os.environ.get("MYSQL_HOST", "mysql.data-mesh.svc.cluster.local"),
                           port=int(os.environ.get("MYSQL_PORT", "3306")), user=os.environ["MYSQL_USER"],
                           password=os.environ["MYSQL_PASSWORD"])
    return conn.cursor()


def _mysql_live_counts(datasets):
    import pymysql
    cur = _mysql_cursor()
    out = {}
    for db in datasets:   # a database the loader never made: no tables
        try:
            out.update(mysql_counts([db], cur))
        except pymysql.err.OperationalError as exc:
            if exc.args[0] != 1049:   # unknown database
                raise
            out[db] = 0
    return out


def timescaledb_counts(datasets, cur):
    """{table: rows} for each dataset's tables in TimescaleDB's one flat database: <dataset> or <dataset>_<file>
    (store_common.file_table), never the metric tables beside them; a dataset with no tables counts as {dataset: 0}."""
    cur.execute("SELECT table_name FROM information_schema.tables WHERE table_schema = 'public'")
    tables = [r[0] for r in cur.fetchall()]
    out = {}
    for ds in datasets:
        mine = [t for t in tables if t == ds or t.startswith(ds + "_")]
        if not mine:
            out[ds] = 0
        for t in mine:
            cur.execute(f'SELECT COUNT(*) FROM "{t}"')
            out[t] = int(cur.fetchone()[0])
    return out


def _timescaledb_live_counts(datasets):
    import psycopg2
    conn = psycopg2.connect(host=os.environ.get("TIMESCALEDB_HOST", "timescaledb.data-mesh.svc.cluster.local"),
                            port=int(os.environ.get("TIMESCALEDB_PORT", "5432")),
                            dbname=os.environ.get("TIMESCALEDB_DB", "timeseries"),
                            user=os.environ.get("TIMESCALEDB_USER", "weyland"),
                            password=os.environ["TIMESCALEDB_PASSWORD"])
    try:
        return timescaledb_counts(datasets, conn.cursor())
    finally:
        conn.close()


def mongodb_counts(datasets, client):
    """{db.collection: docs} for each dataset's collections (<dataset> or <dataset>_<file>, store_common.file_table) in
    the per-domain databases datasets_<domain>; never another database (aidlc_kb, admin); none found = {dataset: 0}."""
    dbs = [d for d in client.list_database_names() if d.startswith("datasets_")]
    colls = {d: client[d].list_collection_names() for d in dbs}
    out = {}
    for ds in datasets:
        mine = [(d, c) for d in dbs for c in colls[d] if c == ds or c.startswith(ds + "_")]
        if not mine:
            out[ds] = 0
        for d, c in mine:
            out[f"{d}.{c}"] = int(client[d][c].count_documents({}))
    return out


def _mongodb_live_counts(datasets):
    import urllib.parse
    from pymongo import MongoClient
    # the same address and sign-in as store_docs._mongo_client, which this pod cannot import
    user = urllib.parse.quote_plus(os.environ.get("MONGO_USER", "weyland"))
    pw = urllib.parse.quote_plus(os.environ["MONGO_PASSWORD"])
    host = os.environ.get("MONGO_HOST", "mongodb.data-mesh.svc.cluster.local")
    client = MongoClient(f"mongodb://{user}:{pw}@{host}:{os.environ.get('MONGO_PORT', '27017')}/?authSource=admin")
    try:
        return mongodb_counts(datasets, client)
    finally:
        client.close()


def cockroachdb_counts(datasets, cur):
    """{db.table: rows} for every table of every dataset database (store_sql: a database per dataset); a database
    that is missing or holds no tables counts as {db: 0}. pg_database first: listing a missing one's tables raises."""
    cur.execute("SELECT datname FROM pg_database")
    present = {r[0] for r in cur.fetchall()}
    out = {}
    for db in datasets:
        tables = []
        if db in present:
            cur.execute(f'SELECT table_name FROM "{db}".information_schema.tables '
                        "WHERE table_schema = 'public' AND table_type = 'BASE TABLE'")
            tables = [r[0] for r in cur.fetchall()]
        if not tables:
            out[db] = 0
        for t in tables:
            cur.execute(f'SELECT COUNT(*) FROM "{db}"."public"."{t}"')
            out[f"{db}.{t}"] = int(cur.fetchone()[0])
    return out


def _cockroachdb_live_counts(datasets):
    import psycopg2
    # insecure single node: root, no password, no TLS (store_sql._cockroach_engine_factory)
    conn = psycopg2.connect(host=os.environ.get("COCKROACH_HOST", "cockroachdb.data-mesh.svc.cluster.local"),
                            port=int(os.environ.get("COCKROACH_PORT", "26257")),
                            user=os.environ.get("COCKROACH_USER", "root"), dbname="defaultdb", sslmode="disable")
    conn.autocommit = True
    try:
        return cockroachdb_counts(datasets, conn.cursor())
    finally:
        conn.close()


def token_ranges(splits):
    """`splits` contiguous (lo, hi] ranges over the whole Murmur3 ring, the first one closed at its low end."""
    lo_ring, hi_ring = -2**63, 2**63 - 1
    step = (hi_ring - lo_ring) // splits
    bounds = [lo_ring + i * step for i in range(splits)] + [hi_ring]
    return list(zip(bounds, bounds[1:]))


def _cassandra_table_rows(session, ks, table, splits):
    pk = sorted((r.position, r.column_name) for r in session.execute(
        "SELECT column_name, kind, position FROM system_schema.columns WHERE keyspace_name=%s AND table_name=%s",
        (ks, table)) if r.kind == "partition_key")
    key = ", ".join(f'"{c}"' for _, c in pk)
    total = 0
    for i, (lo, hi) in enumerate(token_ranges(splits)):
        op = ">=" if i == 0 else ">"
        total += int(session.execute(f'SELECT COUNT(*) FROM "{ks}"."{table}" WHERE token({key}) {op} %s '
                                     f"AND token({key}) <= %s", (lo, hi)).one()[0])
    return total


def cassandra_counts(datasets, session, splits=256):
    """{ks.table: rows} for each dataset's tables (<dataset> or <dataset>_<file>, store_common.file_table) in the
    datasets_<domain> keyspaces; none found = {dataset: 0}. Counted per token range: one COUNT(*) over Last.fm's 17M
    rows outlasts Cassandra's read timeout, a 256th of it does not (live, 2026-12-16: 13.85M rows in 36 s)."""
    tables = [(r.keyspace_name, r.table_name) for r in session.execute(
        "SELECT keyspace_name, table_name FROM system_schema.tables") if r.keyspace_name.startswith("datasets_")]
    out = {}
    for ds in datasets:
        mine = sorted((k, t) for k, t in tables if t == ds or t.startswith(ds + "_"))
        if not mine:
            out[ds] = 0
        for k, t in mine:
            out[f"{k}.{t}"] = _cassandra_table_rows(session, k, t, splits)
    return out


def _cassandra_live_counts(datasets):
    from cassandra.cluster import Cluster
    # the address store_cassandra._cassandra_cluster uses, which this pod cannot import
    cluster = Cluster(os.environ.get("CASSANDRA_HOSTS", "cassandra.data-mesh.svc.cluster.local").split(","),
                      port=int(os.environ.get("CASSANDRA_PORT", "9042")))
    try:
        session = cluster.connect()
        session.default_timeout = 300
        return cassandra_counts(datasets, session)
    finally:
        cluster.shutdown()


def clickhouse_counts(datasets, client):
    """{db.table: rows} for each dataset's tables (<dataset> or <dataset>_<file>, store_common.file_table) in the
    datasets_<domain> databases; never default or system; none found = {dataset: 0}."""
    tables = [(d, t) for d, t in client.query("SELECT database, name FROM system.tables").result_rows
              if d.startswith("datasets_")]
    out = {}
    for ds in datasets:
        mine = sorted((d, t) for d, t in tables if t == ds or t.startswith(ds + "_"))
        if not mine:
            out[ds] = 0
        for d, t in mine:
            out[f"{d}.{t}"] = int(client.command(f"SELECT count() FROM `{d}`.`{t}`"))
    return out


def _clickhouse_live_counts(datasets):
    import clickhouse_connect
    # the address and sign-in store_docs._clickhouse_client uses, which this pod cannot import
    client = clickhouse_connect.get_client(host=os.environ.get("CLICKHOUSE_HOST", "clickhouse.data-mesh.svc.cluster.local"),
                                           port=int(os.environ.get("CLICKHOUSE_PORT", "8123")),
                                           username=os.environ.get("CLICKHOUSE_USER", "default"),
                                           password=os.environ["CLICKHOUSE_PASSWORD"])
    try:
        return clickhouse_counts(datasets, client)
    finally:
        client.close()


def neo4j_counts(tokens, session):
    """{label:<L>: nodes, rel:<R>: relationships} for each token `scope` named; an absent one counts 0."""
    out = {}
    for tok in tokens:
        kind, _, name = tok.partition(":")
        quoted = "`" + name.replace("`", "``") + "`"
        if kind == "label" and name:
            cypher = f"MATCH (n:{quoted}) RETURN count(n) AS n"
        elif kind == "rel" and name:
            cypher = f"MATCH ()-[r:{quoted}]->() RETURN count(r) AS n"
        else:
            raise ValueError(f"not a label:<L> or rel:<R> token: {tok!r}")
        out[tok] = int(session.run(cypher).single()["n"])
    return out


def _neo4j_live_counts(tokens):
    from neo4j import GraphDatabase
    # the address and sign-in store_neo4j._neo4j_driver uses, which this pod cannot import
    driver = GraphDatabase.driver(os.environ.get("NEO4J_URI", "bolt://neo4j.weyland.svc.cluster.local:7687"),
                                  auth=(os.environ.get("NEO4J_USER", "neo4j"), os.environ["NEO4J_PASSWORD"]))
    try:
        with driver.session() as session:
            return neo4j_counts(tokens, session)
    finally:
        driver.close()


def qdrant_counts(datasets, client):
    """{collection: points} for each dataset's collection datasets_<domain>_<dataset> (loaders._run_qdrant), counted
    exactly; never another collection (weyland_chunks); none found = {dataset: 0}."""
    names = [c.name for c in client.get_collections().collections]
    out = {}
    for ds in datasets:
        mine = sorted(n for n in names if n.startswith("datasets_") and n.split("_", 2)[2:] == [ds])
        if not mine:
            out[ds] = 0
        for n in mine:
            out[n] = int(client.count(n, exact=True).count)
    return out


def _qdrant_live_counts(datasets):
    from qdrant_client import QdrantClient
    # the address store_vectors._qdrant_client uses, which this pod cannot import
    client = QdrantClient(host=os.environ.get("QDRANT_HOST", "qdrant.weyland.svc.cluster.local"),
                          port=int(os.environ.get("QDRANT_PORT", "6333")), timeout=300)
    try:
        return qdrant_counts(datasets, client)
    finally:
        client.close()


def _weaviate_dataset_words(name):
    """`DatasetsMusicLpMusiccapsMc` -> `LpMusiccapsMc`: what follows `Datasets` and the one-word domain; None for any
    other class. A scan, not a regex, so no input can make it backtrack."""
    rest = name[len("Datasets"):] if name.startswith("Datasets") else ""
    if not rest[:1].isupper():
        return None
    i = 1
    while i < len(rest) and (rest[i].islower() or rest[i].isdigit()):
        i += 1
    return rest[i:] or None


def weaviate_counts(datasets, client):
    """{class: objects} for each dataset's class Datasets<Domain><Dataset> (store_vectors._weaviate_class: each word
    capitalized, the domain one word), counted by aggregate total_count; never another class (WeylandChunk,
    WeylandDocument); none found = {dataset: 0}."""
    names = list(client.collections.list_all())
    out = {}
    for ds in datasets:
        tail = "".join(p.capitalize() for p in ds.split("_"))
        mine = sorted(n for n in names if _weaviate_dataset_words(n) == tail)
        if not mine:
            out[ds] = 0
        for n in mine:
            out[n] = int(client.collections.get(n).aggregate.over_all(total_count=True).total_count)
    return out


def _weaviate_live_counts(datasets):
    import weaviate
    # the address store_vectors._weaviate_client uses, which this pod cannot import
    host = os.environ.get("WEAVIATE_HOST", "weaviate.weyland.svc.cluster.local")
    client = weaviate.connect_to_custom(
        http_host=host, http_port=int(os.environ.get("WEAVIATE_PORT", "8080")), http_secure=False,
        grpc_host=host, grpc_port=int(os.environ.get("WEAVIATE_GRPC_PORT", "50051")), grpc_secure=False)
    try:
        return weaviate_counts(datasets, client)
    finally:
        client.close()


def opensearch_counts(datasets, client):
    """{index: docs} for each dataset's indices `<dataset>` and `<dataset>_<file>` (store_common.file_table), each
    index given to the LONGEST dataset it names; never another index (system, dashboard samples, top_queries,
    weyland_chunks); none found = {dataset: 0}. A count a shard failed to answer is no count: raises."""
    names = [r["index"] for r in client.cat.indices(format="json", h="index")]
    owner = {}
    for n in names:
        mine = [ds for ds in datasets if n == ds or n.startswith(f"{ds}_")]
        if mine:
            owner[n] = max(mine, key=len)
    out = {}
    for ds in datasets:
        mine = sorted(n for n, o in owner.items() if o == ds)
        if not mine:
            out[ds] = 0
        for n in mine:
            r = client.count(index=n)
            failed = r["_shards"]["failed"]
            if failed:
                raise RuntimeError(f"opensearch {n}: {failed} shard(s) failed the count")
            out[n] = int(r["count"])
    return out


def _opensearch_live_counts(datasets):
    from opensearchpy import OpenSearch
    # the address store_docs._opensearch_client uses, which this pod cannot import (security plugin off: plain HTTP)
    client = OpenSearch(hosts=[{"host": os.environ.get("OPENSEARCH_HOST",
                                                      "opensearch-cluster-master.opensearch.svc.cluster.local"),
                                "port": int(os.environ.get("OPENSEARCH_PORT", "9200"))}],
                        use_ssl=False, verify_certs=False, timeout=300)
    try:
        return opensearch_counts(datasets, client)
    finally:
        client.close()


COUNTERS = {"qdrant": _qdrant_live_counts, "weaviate": _weaviate_live_counts, "opensearch": _opensearch_live_counts,
            "mysql": _mysql_live_counts, "timescaledb": _timescaledb_live_counts, "mongodb": _mongodb_live_counts,
            "cockroachdb": _cockroachdb_live_counts, "cassandra": _cassandra_live_counts,
            "clickhouse": _clickhouse_live_counts, "neo4j": _neo4j_live_counts}


def format_counts(counts):
    return "counts: " + " ".join(f"{k}={counts[k]}" for k in sorted(counts))


def parse_counts(line):
    return {k: int(v) for k, v in (kv.split("=", 1) for kv in line.split()[1:])}


def compare(live, rebuilt):
    if not live or not any(live.values()):
        return 2, ["NOT A PASS: live holds no rows for this store: a match on nothing proves nothing"]
    diffs = [f"DIFF {k} rebuilt={rebuilt.get(k, 'missing')} live={live.get(k, 'missing')}"
             for k in sorted(set(live) | set(rebuilt)) if live.get(k) != rebuilt.get(k)]
    if diffs:
        return 1, diffs
    return 0, [f"MATCH tables={len(live)} rows={sum(live.values())}"]


def _counts_line(path):
    with open(path, encoding="utf-8") as fh:
        lines = [ln.strip() for ln in fh if ln.startswith("counts: ")]
    return parse_counts(lines[-1]) if lines else None


def _cli_compare(live_path, rebuilt_path):
    live = _counts_line(live_path)
    if live is None:
        print("NOT A PASS: no counts from live")
        return 2
    rebuilt = _counts_line(rebuilt_path)
    if rebuilt is None:
        print("DIFF no counts from the rebuilt store (the load or the count failed)")
        return 1
    code, lines = compare(live, rebuilt)
    print("\n".join(lines))
    return code


def main(argv):
    cmd, args = (argv[1], argv[2:]) if len(argv) > 1 else ("", [])
    if cmd == "compare" and len(args) == 2:
        return _cli_compare(*args)
    if cmd == "plan" and len(args) == 1:
        cfgs, stores = _loader_code()
        try:
            repos = _lakefs_repos()
        except Exception as exc:   # no answer from lakeFS: not a plan
            print(f"could not list lakeFS repositories: {type(exc).__name__}: {exc}", file=sys.stderr)
            return 2
        cfgs, skipped = split_by_repo(cfgs, repos, args[0], stores)
        assets, _ = plan(args[0], cfgs, stores)
        if not assets:
            print(f"no loader loads into {args[0]}", file=sys.stderr)
            return 2
        print("assets: " + ",".join(assets))
        print("datasets: " + " ".join(scope(args[0], cfgs, stores)))   # what `counts` counts
        for line in skipped:
            print("skipped: " + line)
        return 0
    if cmd == "counts" and len(args) >= 2 and args[0] in COUNTERS:
        try:
            counts = COUNTERS[args[0]](args[1:])
        except Exception as exc:   # any refusal from the store: reported, never a count
            print(f"count failed: {type(exc).__name__}: {exc}", file=sys.stderr)
            return 2
        print(format_counts(counts))
        return 0
    print("usage: store_counts.py plan <store> | counts <store> <dataset>... | compare <live> <rebuilt>",
          file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
