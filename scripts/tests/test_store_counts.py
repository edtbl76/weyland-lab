"""store_counts.py: which loaders rebuild a store, how many rows it holds, and whether a rebuild matches live
(B273 / EMA-380, docs/dr.md row "Reproducible stores").

Shapes observed 2026-12-15: the loader factory's _STORES entries carry `asset` (mysql, timescaledb, ...) and
`allow(cfg)` (a frozenset, or a dict of per-dataset specs); the four DomainConfig objects are FINANCE/HEALTH/MUSIC/
KINDLE_CFG. The prototype rebuilt finance's MySQL tables to company_financials.company_financials=20741 and
company_meta.company_meta=49, exactly live's. A loader can record a table as "ERROR: ..." and still succeed, so
the verdict is per table, never the run's status.
"""
import importlib.util
import os
import subprocess
import sys
from types import SimpleNamespace

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "..", "lib", "store-rehydrate-rehearsal", "store_counts.py")
spec = importlib.util.spec_from_file_location("store_counts", TOOL)
sc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(sc)


def _store(asset, attr):
    return SimpleNamespace(asset=asset, allow=lambda c: getattr(c, attr))


STORES = [_store("mysql", "mysql_allow"), _store("cassandra", "cassandra_allow")]
CFGS = [SimpleNamespace(domain="health", mysql_allow=frozenset({"nhis", "brfss"}), cassandra_allow={"big_five": "c"}),
        SimpleNamespace(domain="finance", mysql_allow=frozenset({"company_meta"}), cassandra_allow={}),
        SimpleNamespace(domain="kindle", mysql_allow=frozenset(), cassandra_allow={})]


def test_plan_lists_each_domain_loader_and_its_datasets():
    assets, datasets = sc.plan("mysql", CFGS, STORES)
    assert assets == ["datasets_finance_mysql_load", "datasets_health_mysql_load"]
    assert datasets == ["brfss", "company_meta", "nhis"]


def test_plan_reads_dict_allowlists_by_key():
    assets, datasets = sc.plan("cassandra", CFGS, STORES)
    assert assets == ["datasets_health_cassandra_load"]
    assert datasets == ["big_five"]


def test_a_domain_with_no_lakefs_repository_is_skipped_out_loud():
    """B165's kindle domain ships loaders but its lakeFS repository was never created (2026-12-16): there is nothing to
    restore, so the plan leaves it out and says so (owner: "Skip, out loud"). A domain whose repo exists is kept."""
    cfgs = [SimpleNamespace(domain="health", repo="health", mysql_allow=frozenset({"nhis"})),
            SimpleNamespace(domain="kindle", repo="kindle", mysql_allow=frozenset({"books"}))]
    present, skipped = sc.split_by_repo(cfgs, ["finance", "health", "music"], "mysql", STORES)
    assert [c.domain for c in present] == ["health"]
    assert skipped == ["datasets_kindle_mysql_load (no lakeFS repository kindle: nothing to restore)"]


def test_no_domain_is_skipped_when_every_repository_exists():
    cfgs = [SimpleNamespace(domain="health", repo="health", mysql_allow=frozenset({"nhis"})),
            SimpleNamespace(domain="kindle", repo="kindle", mysql_allow=frozenset({"books"}))]
    present, skipped = sc.split_by_repo(cfgs, ["health", "kindle"], "mysql", STORES)
    assert [c.domain for c in present] == ["health", "kindle"] and skipped == []


def test_a_missing_repository_of_a_domain_with_no_loader_for_the_store_is_not_reported():
    cfgs = [SimpleNamespace(domain="kindle", repo="kindle", mysql_allow=frozenset())]
    assert sc.split_by_repo(cfgs, [], "mysql", STORES) == ([], [])


def test_plan_for_an_unknown_store_is_empty():
    assert sc.plan("nosuch", CFGS, STORES) == ([], [])


class FakeCursor:
    def __init__(self, tables, rows):
        self.tables, self.rows, self.result = tables, rows, None

    def execute(self, sql, *args):
        if sql.startswith("SHOW TABLES FROM"):
            db = sql.split("`")[1]
            self.result = [(t,) for t in self.tables.get(db, [])]
        else:
            ref = sql.split("FROM ")[1]
            self.result = [(self.rows[ref.replace("`", "")],)]

    def fetchall(self):
        return self.result

    def fetchone(self):
        return self.result[0]


def test_mysql_counts_every_table_of_every_dataset_database():
    cur = FakeCursor({"nhis": ["adult", "child"], "company_meta": ["company_meta"]},
                     {"nhis.adult": 10, "nhis.child": 3, "company_meta.company_meta": 49})
    assert sc.mysql_counts(["company_meta", "nhis"], cur) == {
        "company_meta.company_meta": 49, "nhis.adult": 10, "nhis.child": 3}


def test_mysql_counts_a_missing_database_as_no_tables():
    cur = FakeCursor({}, {})
    assert sc.mysql_counts(["nhis"], cur) == {"nhis": 0}


class FakePgCursor:
    """TimescaleDB is one flat database: every dataset's tables sit in `public` beside the metric tables
    (eval_scores_ts, ...), named <dataset> or <dataset>_<file> by store_common.file_table (observed 2026-12-15)."""

    def __init__(self, rows):
        self.rows, self.result = rows, None

    def execute(self, sql, params=None):
        if "information_schema.tables" in sql:
            self.result = [(t,) for t in sorted(self.rows)]
        else:
            self.result = [(self.rows[sql.split("FROM ")[1].strip('"')],)]

    def fetchall(self):
        return self.result

    def fetchone(self):
        return self.result[0]


def test_timescaledb_counts_each_datasets_tables_and_nothing_else():
    cur = FakePgCursor({"who_gho_life_expectancy": 5, "who_gho": 2, "fred_macro": 9, "eval_scores_ts": 40,
                        "who_ghost": 1})
    assert sc.timescaledb_counts(["fred_macro", "who_gho"], cur) == {
        "fred_macro": 9, "who_gho": 2, "who_gho_life_expectancy": 5}


def test_timescaledb_counts_a_dataset_with_no_tables_as_zero():
    cur = FakePgCursor({"eval_scores_ts": 40})
    assert sc.timescaledb_counts(["price_daily"], cur) == {"price_daily": 0}


def test_timescaledb_has_a_live_counter():
    assert "timescaledb" in sc.COUNTERS


class FakeMongo:
    """MongoDB: a database datasets_<domain> per domain, a collection per silver file named <dataset> or
    <dataset>_<file> (store_common.file_table); admin, aidlc_kb, config, local beside them (observed 2026-12-15)."""

    def __init__(self, dbs):
        self.dbs = dbs

    def list_database_names(self):
        return sorted(self.dbs)

    def __getitem__(self, db):
        return FakeMongoDb(self.dbs[db])


class FakeMongoDb:
    def __init__(self, colls):
        self.colls = colls

    def list_collection_names(self):
        return sorted(self.colls)

    def __getitem__(self, coll):
        n = self.colls[coll]
        return SimpleNamespace(count_documents=lambda query: n if query == {} else None)


def test_mongodb_counts_each_datasets_collections_in_the_domain_databases():
    client = FakeMongo({"admin": {}, "aidlc_kb": {"who_gho": 7},
                        "datasets_finance": {"company_meta": 49},
                        "datasets_health": {"who_gho_life_expectancy": 5, "open_food_facts": 3, "who_ghost": 1}})
    assert sc.mongodb_counts(["company_meta", "who_gho"], client) == {
        "datasets_finance.company_meta": 49, "datasets_health.who_gho_life_expectancy": 5}


def test_mongodb_counts_a_dataset_with_no_collections_as_zero():
    assert sc.mongodb_counts(["open_food_facts"], FakeMongo({"datasets_health": {}})) == {"open_food_facts": 0}


def test_mongodb_has_a_live_counter():
    assert "mongodb" in sc.COUNTERS


class FakeCrdbCursor:
    """CockroachDB: a database per dataset, a table per silver file in its `public` schema, beside defaultdb,
    postgres, system (observed 2026-12-16); the table list of a database that does not exist raises
    InvalidCatalogName, so pg_database is read first."""

    def __init__(self, dbs):
        self.dbs, self.result = dbs, None

    def execute(self, sql, params=None):
        if "pg_database" in sql:
            self.result = [(d,) for d in sorted(self.dbs) + ["defaultdb", "postgres", "system"]]
        elif "information_schema.tables" in sql:
            db = sql.split('FROM "')[1].split('"')[0]
            assert "table_schema = 'public'" in sql and db in self.dbs
            self.result = [(t,) for t in sorted(self.dbs[db])]
        else:
            db, schema, t = (p.strip('"') for p in sql.split("FROM ")[1].split("."))
            assert schema == "public"
            self.result = [(self.dbs[db][t],)]

    def fetchall(self):
        return self.result

    def fetchone(self):
        return self.result[0]


def test_cockroachdb_counts_every_table_of_every_dataset_database():
    cur = FakeCrdbCursor({"nhis": {"nhis_adult_2020_adult20": 31568, "nhis_adult_2021_adult21": 29482},
                          "company_meta": {"company_meta": 49}, "brfss": {"brfss_2020": 9}})
    assert sc.cockroachdb_counts(["company_meta", "nhis"], cur) == {
        "company_meta.company_meta": 49, "nhis.nhis_adult_2020_adult20": 31568, "nhis.nhis_adult_2021_adult21": 29482}


def test_cockroachdb_counts_a_missing_or_empty_database_as_zero():
    cur = FakeCrdbCursor({"brfss": {}})
    assert sc.cockroachdb_counts(["brfss", "nhis"], cur) == {"brfss": 0, "nhis": 0}


def test_cockroachdb_has_a_live_counter():
    assert "cockroachdb" in sc.COUNTERS


class FakeCassandra:
    """Cassandra: a keyspace datasets_<domain> per domain, a table per silver file named <dataset> or <dataset>_<file>
    (store_common.file_table), each with its own partition key (lastfm: user_id, who_gho_*: spatialdim; observed
    2026-12-16). A plain COUNT(*) over 17M rows times out, so rows are counted per token range; each table here is the
    tokens of its rows, and a range query answers how many fall inside it."""

    def __init__(self, tables):
        self.tables, self.queries = tables, []   # {(ks, table): (partition key columns, [row tokens])}

    def execute(self, sql, params=None):
        self.queries.append(sql)
        if "system_schema.tables" in sql:
            return [SimpleNamespace(keyspace_name=k, table_name=t) for k, t in sorted(self.tables)]
        if "system_schema.columns" in sql:
            pk = self.tables[params][0]
            return [SimpleNamespace(column_name=c, kind="partition_key", position=i) for i, c in reversed(list(enumerate(pk)))] + [
                SimpleNamespace(column_name="row_id", kind="clustering", position=0)]
        ks, table = sql.split("FROM ")[1].split(" ")[0].replace('"', "").split(".")
        pk, tokens = self.tables[(ks, table)]
        assert f"token({', '.join(chr(34) + c + chr(34) for c in pk)})" in sql
        lo, hi = params
        inside = [t for t in tokens if (t >= lo if " >= " in sql else t > lo) and t <= hi]
        return SimpleNamespace(one=lambda: (len(inside),))


def test_cassandra_counts_every_row_once_across_the_whole_token_ring():
    ends = [-2**63, -1, 0, 1, 2**63 - 1]
    s = FakeCassandra({("datasets_music", "lastfm"): (["user_id"], ends + [5, 2**62]),
                       ("datasets_health", "who_gho_adult_obesity"): (["spatialdim"], [3]),
                       ("datasets_health", "big_five_big5_data"): (["country", "year"], ends),
                       ("system", "who_gho"): (["x"], [1])})
    assert sc.cassandra_counts(["lastfm", "who_gho", "big_five"], s, splits=4) == {
        "datasets_music.lastfm": 7, "datasets_health.who_gho_adult_obesity": 1, "datasets_health.big_five_big5_data": 5}


def test_cassandra_counts_a_dataset_with_no_tables_as_zero():
    assert sc.cassandra_counts(["price_daily"], FakeCassandra({}), splits=4) == {"price_daily": 0}


def test_cassandra_token_ranges_tile_the_ring():
    ranges = sc.token_ranges(256)
    assert ranges[0][0] == -2**63 and ranges[-1][1] == 2**63 - 1 and len(ranges) == 256
    assert all(a[1] == b[0] for a, b in zip(ranges, ranges[1:]))


def test_cassandra_has_a_live_counter():
    assert "cassandra" in sc.COUNTERS


class FakeClickHouse:
    """ClickHouse: a database datasets_<domain> per domain, a MergeTree table per silver file named <dataset> or
    <dataset>_<file> (store_common.file_table), beside default and system (observed 2026-12-16)."""

    def __init__(self, tables):
        self.tables = tables   # {(db, table): rows}

    def query(self, sql):
        assert "system.tables" in sql
        return SimpleNamespace(result_rows=sorted(self.tables))

    def command(self, sql):
        db, table = sql.split("FROM ")[1].replace("`", "").split(".")
        return self.tables[(db, table)]


def test_clickhouse_counts_each_datasets_tables_in_the_domain_databases():
    ch = FakeClickHouse({("datasets_music", "lp_musiccaps_mc_test"): 2858, ("datasets_music", "lp_musiccaps_mtt_test"): 5329,
                         ("datasets_finance", "company_meta"): 49, ("default", "company_meta"): 3,
                         ("system", "lp_musiccaps_mc"): 1})
    assert sc.clickhouse_counts(["company_meta", "lp_musiccaps_mc"], ch) == {
        "datasets_finance.company_meta": 49, "datasets_music.lp_musiccaps_mc_test": 2858}


def test_clickhouse_counts_a_dataset_with_no_tables_as_zero():
    assert sc.clickhouse_counts(["fred_macro"], FakeClickHouse({})) == {"fred_macro": 0}


def test_clickhouse_has_a_live_counter():
    assert "clickhouse" in sc.COUNTERS


GRAPH = {"lastfm": {"nodes": [{"label": "User", "key": "user_id"}, {"label": "Artist", "key": "name"}],
                    "edges": [{"rel": "PLAYS", "src": ("User", "user_id", "u"), "dst": ("Artist", "name", "a")}]},
         "audioset": {"nodes": [{"label": "Clip", "key": "ytid"}],
                      "edges": [{"rel": "HAS_LABEL", "src": ("Clip", "ytid", "ytid"), "dst": ("Label", "name", "l"),
                                 "dst_list": True}]}}


def test_neo4j_scope_is_every_label_and_relationship_the_live_specs_name():
    """Live Neo4j also holds graphs these loaders never build (Chunk, Document, Stage, ...; observed 2026-12-16), so
    the count covers exactly what the specs make: node labels, edge endpoint labels (a list edge MERGEs its :Label
    nodes) and relationship types."""
    cfgs = [SimpleNamespace(domain="music", neo4j_allow=GRAPH), SimpleNamespace(domain="kindle", neo4j_allow={})]
    assert sc.scope("neo4j", cfgs, [_store("neo4j", "neo4j_allow")]) == [
        "label:Artist", "label:Clip", "label:Label", "label:User", "rel:HAS_LABEL", "rel:PLAYS"]


def test_scope_of_a_table_store_is_its_datasets():
    assert sc.scope("mysql", CFGS, STORES) == ["brfss", "company_meta", "nhis"]


class FakeNeo4j:
    def __init__(self, labels, rels):
        self.labels, self.rels = labels, rels

    def run(self, cypher):
        name = cypher.split("`")[1]
        n = (self.rels if cypher.startswith("MATCH ()-[") else self.labels).get(name, 0)
        return SimpleNamespace(single=lambda: {"n": n})


def test_neo4j_counts_each_label_and_relationship_in_scope_only():
    s = FakeNeo4j({"User": 5, "Artist": 2, "Chunk": 99}, {"PLAYS": 7, "NEXT": 9})
    assert sc.neo4j_counts(["label:Artist", "label:User", "rel:PLAYS", "rel:BY"], s) == {
        "label:Artist": 2, "label:User": 5, "rel:PLAYS": 7, "rel:BY": 0}


def test_neo4j_counts_refuse_a_token_that_is_not_a_label_or_relationship():
    with pytest.raises(ValueError):
        sc.neo4j_counts(["lastfm"], FakeNeo4j({}, {}))


def test_neo4j_has_a_live_counter():
    assert "neo4j" in sc.COUNTERS


class FakeQdrant:
    """Qdrant: a collection datasets_<domain>_<dataset> per dataset, beside weyland_chunks (the RAG KB; observed
    2026-12-16). Domain names hold no underscore, so the dataset is everything after the second one."""

    def __init__(self, points):
        self.points = points

    def get_collections(self):
        return SimpleNamespace(collections=[SimpleNamespace(name=n) for n in sorted(self.points)])

    def count(self, name, exact=False):
        assert exact, "an approximate count is no proof"
        return SimpleNamespace(count=self.points[name])


def test_qdrant_counts_each_datasets_collection_exactly_and_nothing_else():
    q = FakeQdrant({"datasets_music_lp_musiccaps_mc": 5521, "datasets_music_lp_musiccaps_mtt": 25860,
                    "datasets_health_big_five": 19719, "weyland_chunks": 10992})
    assert sc.qdrant_counts(["big_five", "lp_musiccaps_mc"], q) == {
        "datasets_health_big_five": 19719, "datasets_music_lp_musiccaps_mc": 5521}


def test_qdrant_counts_a_dataset_with_no_collection_as_zero():
    assert sc.qdrant_counts(["books"], FakeQdrant({"weyland_chunks": 3})) == {"books": 0}


def test_qdrant_has_a_live_counter():
    assert "qdrant" in sc.COUNTERS


class FakeWeaviate:
    """Weaviate client 4.22 (observed 2026-12-16): collections.list_all() is a dict keyed by class name, a class
    Datasets<Domain><Dataset> per dataset (store_vectors._weaviate_class) beside WeylandChunk and WeylandDocument (the
    RAG KB); a class's size is aggregate.over_all(total_count=True).total_count."""

    def __init__(self, objects):
        self.objects = objects
        self.collections = SimpleNamespace(list_all=lambda: {n: object() for n in objects}, get=self._get)

    def _get(self, name):
        def over_all(total_count=False):
            assert total_count, "no total_count asked is no count"
            return SimpleNamespace(total_count=self.objects[name])
        return SimpleNamespace(aggregate=SimpleNamespace(over_all=over_all))


def test_weaviate_counts_each_datasets_class_and_nothing_else():
    w = FakeWeaviate({"DatasetsMusicLpMusiccapsMc": 5521, "DatasetsMusicLpMusiccapsMtt": 25860,
                      "DatasetsHealthBigFive": 19719, "WeylandChunk": 10992, "WeylandDocument": 400})
    assert sc.weaviate_counts(["big_five", "lp_musiccaps_mc"], w) == {
        "DatasetsHealthBigFive": 19719, "DatasetsMusicLpMusiccapsMc": 5521}


def test_weaviate_never_matches_a_dataset_on_the_tail_of_a_longer_one():
    """`mc` is not `lp_musiccaps_mc`: the class is the domain word, then exactly the dataset's words."""
    w = FakeWeaviate({"DatasetsMusicLpMusiccapsMc": 5521})
    assert sc.weaviate_counts(["mc"], w) == {"mc": 0}


def test_weaviate_counts_a_dataset_with_no_class_as_zero():
    assert sc.weaviate_counts(["books"], FakeWeaviate({"WeylandChunk": 3})) == {"books": 0}


def test_weaviate_has_a_live_counter():
    assert "weaviate" in sc.COUNTERS


class FakeOpenSearch:
    """opensearch-py 3.2 (observed 2026-12-19): cat.indices(format="json", h="index") is a list of {"index": name};
    count(index=) is {"count": n, "_shards": {..., "failed": f}}. A dataset's indices are `<dataset>` and
    `<dataset>_<file>` (store_common.file_table), beside system, dashboard-sample, top_queries and weyland_chunks."""

    def __init__(self, docs, failed=0):
        self.docs, self.failed = docs, failed
        self.cat = SimpleNamespace(indices=self._cat)

    def _cat(self, format=None, h=None):
        assert format == "json"
        return [{"index": n} for n in self.docs]

    def count(self, index):
        return {"count": self.docs[index], "_shards": {"total": 1, "successful": 1 - self.failed, "skipped": 0,
                                                       "failed": self.failed}}


LIVE_OS = {"gtzan": 443, "lp_musiccaps_mc_test": 2858, "lp_musiccaps_mc_train": 2663, "lp_musiccaps_mtt_test": 5329,
           "big_five_big5_data": 19719, "weyland_chunks": 7178, ".kibana_1": 279,
           "opensearch_dashboards_sample_data_logs": 14074, "top_queries-2026.12.19-19081": 68}


def test_opensearch_counts_each_datasets_indices_and_nothing_else():
    assert sc.opensearch_counts(["gtzan", "lp_musiccaps_mc", "big_five"], FakeOpenSearch(LIVE_OS)) == {
        "gtzan": 443, "lp_musiccaps_mc_test": 2858, "lp_musiccaps_mc_train": 2663, "big_five_big5_data": 19719}


def test_opensearch_gives_an_index_to_the_longest_dataset_it_names():
    """`lp_musiccaps_mtt_test` is lp_musiccaps_mtt's, never a file of a dataset called `lp_musiccaps`."""
    os_ = FakeOpenSearch({"lp_musiccaps_mtt_test": 5329})
    assert sc.opensearch_counts(["lp_musiccaps", "lp_musiccaps_mtt"], os_) == {
        "lp_musiccaps": 0, "lp_musiccaps_mtt_test": 5329}


def test_opensearch_counts_a_dataset_with_no_index_as_zero():
    assert sc.opensearch_counts(["books"], FakeOpenSearch(LIVE_OS)) == {"books": 0}


def test_opensearch_refuses_a_count_a_shard_failed():
    with pytest.raises(RuntimeError, match="gtzan.*1 shard"):
        sc.opensearch_counts(["gtzan"], FakeOpenSearch({"gtzan": 443}, failed=1))


def test_opensearch_has_a_live_counter():
    assert "opensearch" in sc.COUNTERS


@pytest.mark.parametrize("store", sorted(sc.COUNTERS))
def test_counters_do_not_import_the_loader_package(store):
    """The rehearsal pod runs `python3 /rehearsal/store_counts.py counts`, where weyland_pipeline is NOT importable
    (only the live pod's `python3 -` from /app finds it): the first MongoDB run (2026-12-16) loaded every collection
    and then failed to count with ModuleNotFoundError. Counters connect with the store's own client library."""
    import inspect
    assert "weyland_pipeline" not in inspect.getsource(sc.COUNTERS[store])


def test_format_and_parse_round_trip():
    line = sc.format_counts({"b.t": 2, "a.t": 1})
    assert line == "counts: a.t=1 b.t=2"
    assert sc.parse_counts(line) == {"a.t": 1, "b.t": 2}


def test_compare_equal_counts_is_a_match():
    code, lines = sc.compare({"a.t": 1, "b.t": 2}, {"a.t": 1, "b.t": 2})
    assert code == 0
    assert lines == ["MATCH tables=2 rows=3"]


def test_compare_a_short_table_is_a_fail():
    code, lines = sc.compare({"a.t": 10, "b.t": 2}, {"a.t": 7, "b.t": 2})
    assert code == 1
    assert lines == ["DIFF a.t rebuilt=7 live=10"]


def test_compare_a_missing_and_an_extra_table_are_fails():
    code, lines = sc.compare({"a.t": 1}, {"b.t": 1})
    assert code == 1
    assert lines == ["DIFF a.t rebuilt=missing live=1", "DIFF b.t rebuilt=1 live=missing"]


def test_compare_an_empty_live_is_not_a_pass():
    code, lines = sc.compare({}, {"a.t": 1})
    assert code == 2
    assert "live holds no rows" in lines[0]


def test_compare_a_live_of_only_zeros_is_not_a_pass():
    code, lines = sc.compare({"a.t": 0}, {"a.t": 0})
    assert code == 2


def _cli(tmp_path, live, rebuilt):
    (tmp_path / "live").write_text(live)
    (tmp_path / "rebuilt").write_text(rebuilt)
    return subprocess.run([sys.executable, TOOL, "compare", str(tmp_path / "live"), str(tmp_path / "rebuilt")],
                          capture_output=True, text=True)


def test_cli_compare_reads_the_counts_lines(tmp_path):
    r = _cli(tmp_path, "noise\ncounts: a.t=5\n", "counts: a.t=5\n")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "MATCH tables=1 rows=5" in r.stdout


def test_cli_compare_without_a_rebuilt_counts_line_is_a_fail(tmp_path):
    r = _cli(tmp_path, "counts: a.t=5\n", "Error: Materialization failed.\n")
    assert r.returncode == 1
    assert "no counts from the rebuilt store" in r.stdout


def test_cli_compare_without_live_counts_is_not_a_pass(tmp_path):
    r = _cli(tmp_path, "", "counts: a.t=5\n")
    assert r.returncode == 2


@pytest.mark.parametrize("args", [[], ["nosuch"], ["compare", "one-file"]])
def test_cli_usage(args):
    r = subprocess.run([sys.executable, TOOL, *args], capture_output=True, text=True)
    assert r.returncode == 2
