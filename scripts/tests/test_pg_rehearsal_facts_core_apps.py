"""Tests for the Unleash, GlitchTip, Langfuse and Superset profiles of scripts/lib/sqlite-restore-rehearsal/facts.py
(B273 / EMA-380, 2026-12-13).

These four are compared with the restored rows, not with live (Langfuse and Unleash sit behind Keycloak sign-in;
GlitchTip and Superset have no credential an agent holds), so what each collector reports has to be something the
restored APP serves, behind its own credential:
  unleash    the admin token lists projects and flags; the `weyland-ship-enabled` deploy gate's state in development
  glitchtip  an event sent with each real DSN is accepted (the key is taken from the DSN, the host never: a DSN names
             live GlitchTip)
  langfuse   each project key pair is accepted; projects, prompts, LLM connections and traces are listed through it
  superset   a sign-in, the object counts, and every saved database connection read back (each read decrypts the
             connection with the restored secret key)
Response shapes are copied from the live APIs (Unleash 8.0.1, Langfuse 3.227, GlitchTip 6.2), observed 2026-12-13.
"""
import base64
import hashlib
import http.server
import io
import json
import os
import sys
import threading
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

from test_pg_rehearsal_facts import _kv, _run, _serve, facts  # noqa: E402  (it puts facts.py on sys.path)

UNLEASH_TOKEN = "*:*.unleash-admin-not-real"
DSN_A = "http://aaaa1111bbbb2222cccc3333dddd4444@glitchtip.weyland.svc.cluster.local:8000/1"
DSN_B = "https://eeee5555ffff6666aaaa7777bbbb8888@glitchtip.weyland.lab/2"
LF_PAIRS = [("pk-lf-a-not-real", "sk-lf-a-not-real"), ("pk-lf-b-not-real", "sk-lf-b-not-real")]
SS_USER = "rehearsal-admin"
SS_PASS = "ss-pass-not-real"
SS_TOKEN = "ss-jwt-not-real"


# ── Unleash ───────────────────────────────────────────────────────────────────────────────────────────────────────────
def _unleash(token=UNLEASH_TOKEN, ship=True, total=None):
    feats = [{"name": "TestFlag", "project": "default",
              "environments": [{"name": "development", "enabled": True}, {"name": "production", "enabled": False}]},
             {"name": "weyland-ship-enabled", "project": "default",
              "environments": [{"name": "development", "enabled": ship}, {"name": "production", "enabled": False}]}]

    def get(path, headers):
        if headers.get("Authorization") != token:  # live: a raw token, no scheme
            return 401, {"name": "AuthenticationRequired", "message": "You must log in to use Unleash."}
        if path == "/api/admin/projects":
            return 200, {"version": 1, "projects": [{"id": "default", "name": "Default", "featureCount": 2}]}
        if path.startswith("/api/admin/search/features"):
            return 200, {"features": feats, "total": len(feats) if total is None else total}
        return 404, None

    return _serve(get)


def test_unleash_admin_token_lists_projects_flags_and_the_deploy_gate():
    srv, url = _unleash()
    try:
        code, out = _run("unleash", url, [UNLEASH_TOKEN])
    finally:
        srv.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["projects"] == "1"
    assert kv["features"] == "2"
    assert kv["ship_flag"] == "on"
    assert len(kv["flag_states"]) == 12
    assert UNLEASH_TOKEN not in out


def test_unleash_deploy_gate_held_reads_off():
    srv, url = _unleash(ship=False)
    try:
        _, out = _run("unleash", url, [UNLEASH_TOKEN])
    finally:
        srv.shutdown()
    assert _kv(out)["ship_flag"] == "off"


def test_unleash_token_the_restored_db_does_not_hold_is_auth_fail():
    srv, url = _unleash(token="*:*.other")
    try:
        _, out = _run("unleash", url, [UNLEASH_TOKEN])
    finally:
        srv.shutdown()
    assert out.strip() == "facts: auth=fail:401"


def test_unleash_flag_list_cut_short_is_an_error():
    srv, url = _unleash(total=40)
    try:
        _, out = _run("unleash", url, [UNLEASH_TOKEN])
    finally:
        srv.shutdown()
    assert out.startswith("facts: error=")


# ── GlitchTip ─────────────────────────────────────────────────────────────────────────────────────────────────────────
def _glitchtip(keys=None, seen=None):
    keys = {"1": "aaaa1111bbbb2222cccc3333dddd4444", "2": "eeee5555ffff6666aaaa7777bbbb8888"} if keys is None else keys
    seen = [] if seen is None else seen

    def post(path, _headers, body):
        parsed = urllib.parse.urlsplit(path)
        project = parsed.path.split("/")[2]
        key = urllib.parse.parse_qs(parsed.query).get("sentry_key", [""])[0]
        seen.append((parsed.path, key))
        assert parsed.path == f"/api/{project}/store/"
        assert json.loads(body)["event_id"]
        if keys.get(project) != key:  # live 6.2: an unknown DSN key is refused
            return 401, {"detail": "Unauthorized"}
        return 200, {"event_id": json.loads(body)["event_id"]}

    return _serve(lambda *_: (404, None), post, health="/")


def test_glitchtip_each_dsn_is_accepted_by_the_restored_app_never_the_host_in_it():
    seen = []
    srv, url = _glitchtip(seen=seen)
    try:
        code, out = _run("glitchtip", url, [DSN_A, DSN_B])
    finally:
        srv.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["dsns"] == "2"
    assert kv["accepted"] == "2"
    assert [p for p, _ in seen] == ["/api/1/store/", "/api/2/store/"]  # posted to the URL given, not the DSN host
    assert "aaaa1111" not in out and "eeee5555" not in out


def test_glitchtip_dsn_key_unknown_to_the_restored_db_lowers_accepted():
    srv, url = _glitchtip(keys={"1": "aaaa1111bbbb2222cccc3333dddd4444"})
    try:
        _, out = _run("glitchtip", url, [DSN_A, DSN_B])
    finally:
        srv.shutdown()
    kv = _kv(out)
    assert kv["dsns"] == "2"
    assert kv["accepted"] == "1"


# ── Langfuse ──────────────────────────────────────────────────────────────────────────────────────────────────────────
LF_PROJECTS = {LF_PAIRS[0]: ("p1", "weyland-platform"), LF_PAIRS[1]: ("p2", "dify")}


LF_TRACES = {"p1": 30125, "p2": 8}   # live's root observations per project, 2026-12-24 (Metrics v2 = events_full)
LF_V3_TRACES = {"p1": 30058, "p2": 4}   # the legacy traces table, which stops growing at events_only (B276)


def _metrics_query(path):
    """The Metrics v2 query a request carries, or None when it is not a count of root observations."""
    q = json.loads(urllib.parse.parse_qs(urllib.parse.urlsplit(path).query)["query"][0])
    roots = {"column": "isRootObservation", "operator": "=", "value": True, "type": "boolean"}
    ok = q.get("view") == "observations" and roots in q.get("filters", []) \
        and {"measure": "count", "aggregation": "count"} in q.get("metrics", [])
    return q if ok else None


def _langfuse(pairs=None, prompts=150, traces=None, metrics_reply=None):
    traces = LF_TRACES if traces is None else traces
    pairs = LF_PROJECTS if pairs is None else pairs

    def project(headers):
        raw = headers.get("Authorization", "")
        if not raw.startswith("Basic "):
            return None
        pk, sk = base64.b64decode(raw[6:]).decode().split(":", 1)
        return pairs.get((pk, sk))

    def get(path, headers):
        p = project(headers)
        if p is None:
            return 401, {"message": "Invalid credentials. Confirm that you've configured the correct host."}
        pid, name = p
        n = prompts if pid == "p1" else 0
        if path == "/api/public/projects":
            return 200, {"data": [{"id": pid, "name": name, "organization": {"id": "o1", "name": "weyland"}}]}
        if path.startswith("/api/public/v2/prompts"):
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(path).query)
            page, limit = int(q["page"][0]), int(q["limit"][0])
            rows = [{"name": f"p{i}", "versions": [1, 2] if i == 0 else [1]} for i in range(n)]
            pages = -(-n // limit)
            return 200, {"data": rows[(page - 1) * limit: page * limit],
                         "meta": {"page": page, "limit": limit, "totalPages": pages, "totalItems": n}}
        if path.startswith("/api/public/v2/metrics"):   # live 4.95.0's shape, observed 2026-12-24 (0 when empty)
            if _metrics_query(path) is None:
                return 400, {"message": "not a count of root observations"}
            if metrics_reply is not None:
                return 200, metrics_reply
            return 200, {"data": [{"count_count": traces.get(pid, 0)}]}
        if path.startswith("/api/public/traces"):   # v1 reads the legacy table: stale once v4 is the model
            n = LF_V3_TRACES.get(pid, 0) if traces else 0
            return 200, {"data": [{"id": "t1"}] if n else [],
                         "meta": {"page": 1, "limit": 1, "totalItems": n, "totalPages": n}}
        if path.startswith("/api/public/llm-connections"):
            data = [{"id": "c1", "provider": "litellm", "displaySecretKey": "...itch"}] if pid == "p1" else []
            return 200, {"data": data, "meta": {"page": 1, "limit": 50, "totalItems": len(data), "totalPages": 1}}
        return 404, None

    return _serve(get, health="/api/public/health")


def _lf_lines(pairs=LF_PAIRS):
    return [x for pair in pairs for x in pair]


def test_langfuse_each_key_pair_is_accepted_and_reaches_its_project():
    srv, url = _langfuse()
    try:
        code, out = _run("langfuse", url, _lf_lines())
    finally:
        srv.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["keypairs"] == "2"
    assert kv["accepted"] == "2"
    assert kv["projects"] == "2"
    assert kv["prompt_names"] == "150"  # across pages of 100
    assert kv["prompt_versions"] == "151"
    assert kv["llm_connections"] == "1"
    assert kv["traces"] == "30133"  # root observations summed over the projects (B276: Metrics v2, the v4 model)
    for pk, sk in LF_PAIRS:
        assert pk not in out and sk not in out


def test_langfuse_key_pair_the_restored_db_does_not_hold_lowers_accepted():
    srv, url = _langfuse(pairs={LF_PAIRS[0]: LF_PROJECTS[LF_PAIRS[0]]})
    try:
        _, out = _run("langfuse", url, _lf_lines())
    finally:
        srv.shutdown()
    kv = _kv(out)
    assert kv["keypairs"] == "2"
    assert kv["accepted"] == "1"
    assert kv["projects"] == "1"


def test_langfuse_traces_count_only_the_projects_whose_key_was_accepted():
    srv, url = _langfuse(pairs={LF_PAIRS[0]: LF_PROJECTS[LF_PAIRS[0]]})
    try:
        _, out = _run("langfuse", url, _lf_lines())
    finally:
        srv.shutdown()
    assert _kv(out)["traces"] == "30125"


def test_langfuse_an_empty_clickhouse_serves_zero_traces():
    srv, url = _langfuse(traces={})
    try:
        _, out = _run("langfuse", url, _lf_lines())
    finally:
        srv.shutdown()
    assert _kv(out)["traces"] == "0"


def test_langfuse_a_metrics_reply_without_a_count_is_an_error_not_zero():
    for reply in ({"data": [{}]}, {"data": []}, {}):
        srv, url = _langfuse(metrics_reply=reply)
        try:
            _, out = _run("langfuse", url, _lf_lines())
        finally:
            srv.shutdown()
        assert out.startswith("facts: error="), (reply, out)


def test_langfuse_odd_number_of_key_lines_is_an_error():
    srv, url = _langfuse()
    try:
        _, out = _run("langfuse", url, _lf_lines()[:3])
    finally:
        srv.shutdown()
    assert out.startswith("facts: error=")


# ── Superset ──────────────────────────────────────────────────────────────────────────────────────────────────────────
def _superset(password=SS_PASS, broken_dbs=(), broken_lists=()):
    counts = {"dashboard": 14, "chart": 61, "dataset": 132}
    dbs = [1, 2, 3]

    def get(path, headers):
        if headers.get("Authorization") != f"Bearer {SS_TOKEN}":
            return 401, {"msg": "Missing Authorization Header"}
        base = urllib.parse.urlsplit(path).path
        for kind, n in counts.items():
            if base == f"/api/v1/{kind}/" and kind in broken_lists:  # live, wrong SECRET_KEY: the dashboard list 500s
                return 500, {"message": "Fatal error"}
            if base == f"/api/v1/{kind}/":
                return 200, {"count": n, "ids": [], "result": []}
        if base == "/api/v1/database/":
            return 200, {"count": len(dbs), "ids": dbs, "result": [{"id": i} for i in dbs]}
        for i in dbs:
            if base == f"/api/v1/database/{i}/connection":
                if i in broken_dbs:  # a wrong SECRET_KEY: the encrypted password cannot be read
                    return 500, {"message": "Fatal error"}
                return 200, {"id": i, "result": {"database_name": f"db{i}"}}
        return 404, None

    def post(path, _headers, body):
        if path != "/api/v1/security/login":
            return 404, None
        req = json.loads(body)
        assert req["provider"] == "db"
        if req["username"] != SS_USER or req["password"] != password:
            return 401, {"message": "Not authorized"}
        return 200, {"access_token": SS_TOKEN}

    return _serve(get, post)


def test_superset_sign_in_counts_and_every_connection_read_back():
    srv, url = _superset()
    try:
        code, out = _run("superset", url, [SS_USER, SS_PASS])
    finally:
        srv.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["dashboards"] == "14"
    assert kv["charts"] == "61"
    assert kv["datasets"] == "132"
    assert kv["databases"] == "3"
    assert kv["databases_readable"] == "3"
    for secret in (SS_PASS, SS_TOKEN):
        assert secret not in out


def test_superset_connection_that_cannot_be_decrypted_is_a_fact_not_a_crash():
    srv, url = _superset(broken_dbs=(2,))
    try:
        _, out = _run("superset", url, [SS_USER, SS_PASS])
    finally:
        srv.shutdown()
    kv = _kv(out)
    assert kv["databases"] == "3"
    assert kv["databases_readable"] == "2"


def test_superset_list_that_fails_is_a_fact_and_the_connections_are_still_read():
    """--break, 2026-12-13: with a wrong SECRET_KEY the dashboard list 500'd before any connection was read back, so
    the run could not show whether the connection reads decrypt. Each count is a fact (`fail:<code>`), never an abort."""
    srv, url = _superset(broken_dbs=(1, 2, 3), broken_lists=("dashboard",))
    try:
        _, out = _run("superset", url, [SS_USER, SS_PASS])
    finally:
        srv.shutdown()
    kv = _kv(out)
    assert kv["dashboards"] == "fail:500"
    assert kv["charts"] == "61"
    assert kv["databases_readable"] == "0"


def test_an_http_error_names_the_endpoint_that_failed():
    """A wrong SECRET_KEY 500'd some Superset call outside the connection reads (first --break run, 2026-12-13): the
    error line must say which, or a FAIL cannot be told from an unrelated one."""
    srv, url = _superset(password=SS_PASS)
    try:
        orig = facts.superset

        def boom(api):
            api.get("/api/v1/nope/")
        facts.APPS["superset"] = facts.APPS["superset"][:2] + (boom,) + facts.APPS["superset"][3:]
        _, out = _run("superset", url, [SS_USER, SS_PASS])
    finally:
        facts.APPS["superset"] = facts.APPS["superset"][:2] + (orig,) + facts.APPS["superset"][3:]
        srv.shutdown()
    assert out.strip() == "facts: error=HTTPError:401:/api/v1/nope/"  # the stand-in never signs in


def test_superset_refused_sign_in_is_auth_fail():
    srv, url = _superset(password="other")
    try:
        _, out = _run("superset", url, [SS_USER, SS_PASS])
    finally:
        srv.shutdown()
    assert out.strip() == "facts: auth=fail:401"


# ── Lightdash ─────────────────────────────────────────────────────────────────────────────────────────────────────────
LD_TOKEN = "ld-token-not-real"


def _lightdash(token=LD_TOKEN, broken_project=False):
    def get(path, headers):
        if headers.get("Authorization") != f"ApiKey {token}":  # live: `ApiKey <token>` (its OpenAPI spec)
            return 401, {"status": "error", "error": {"statusCode": 401, "name": "AuthorizationError"}}
        if path == "/api/v1/org/projects":
            return 200, {"status": "ok", "results": [{"projectUuid": "p-1", "name": "weyland"}]}
        if path == "/api/v1/projects/p-1":
            if broken_project:  # a wrong LIGHTDASH_SECRET: the warehouse credentials cannot be decrypted
                return 500, {"status": "error", "error": {"statusCode": 500, "name": "UnexpectedServerError"}}
            return 200, {"status": "ok", "results": {"projectUuid": "p-1", "warehouseConnection": {"type": "trino"}}}
        if path == "/api/v1/projects/p-1/charts":
            return 200, {"status": "ok", "results": [{"uuid": f"c{i}"} for i in range(21)]}
        if path == "/api/v1/projects/p-1/dashboards":
            return 200, {"status": "ok", "results": [{"uuid": f"d{i}"} for i in range(5)]}
        if path == "/api/v1/projects/p-1/spaces":
            return 200, {"status": "ok", "results": [{"uuid": "s1"}]}
        return 404, None

    return _serve(get, health="/api/v1/health")


def test_lightdash_token_lists_content_and_each_project_warehouse_decrypts():
    srv, url = _lightdash()
    try:
        code, out = _run("lightdash", url, [LD_TOKEN])
    finally:
        srv.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["projects"] == "1"
    assert kv["warehouses_readable"] == "1"
    assert kv["spaces"] == "1"
    assert kv["charts"] == "21"
    assert kv["dashboards"] == "5"
    assert LD_TOKEN not in out


def test_lightdash_warehouse_that_cannot_be_decrypted_is_a_fact_not_a_crash():
    srv, url = _lightdash(broken_project=True)
    try:
        _, out = _run("lightdash", url, [LD_TOKEN])
    finally:
        srv.shutdown()
    kv = _kv(out)
    assert kv["projects"] == "1"
    assert kv["warehouses_readable"] == "0"


def test_lightdash_unknown_token_is_auth_fail():
    srv, url = _lightdash(token="other")
    try:
        _, out = _run("lightdash", url, [LD_TOKEN])
    finally:
        srv.shutdown()
    assert out.strip() == "facts: auth=fail:401"


# ── weyland (the tool server on the weyland database) ─────────────────────────────────────────────────────────────────
def _tool_server(hits=5, runs=(57, 56), models=4):
    def get(path, _headers):
        if path == "/evals/runs":
            return 200, {"runs": [{"id": i, "status": "scored"} for i in runs]}
        if path == "/evals/leaderboard":
            return 200, {"run_id": runs[0], "leaderboard": [{"model": f"m{i}"} for i in range(models)]}
        return 404, None

    def post(path, _headers, body):
        if path != "/context/search?backend=pgvector":
            return 404, None
        req = json.loads(body)
        rows = [{"source": f"doc{i}.md", "chunk_index": i, "similarity": 0.8, "content": "text"}
                for i in range(min(hits, req["limit"]))]
        return 200, {"query": req["query"], "results": rows}

    return _serve(get, post, health="/ready")


def test_weyland_search_over_the_restored_chunks_and_the_eval_history():
    srv, url = _tool_server()
    try:
        code, out = _run("weyland", url, [])
    finally:
        srv.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["search_limit"] == "5"
    assert kv["search_hits"] == "5"
    assert len(kv["search_sources"]) == 12
    assert kv["latest_run"] == "57"
    assert kv["leaderboard_models"] == "4"


def test_weyland_search_with_no_chunks_reports_zero_hits():
    srv, url = _tool_server(hits=0)
    try:
        _, out = _run("weyland", url, [])
    finally:
        srv.shutdown()
    assert _kv(out)["search_hits"] == "0"


# ── Nessie (data mesh) ────────────────────────────────────────────────────────────────────────────────────────────────
NS_HASH = "e8040b2fbba35924d18e64adcc2f403d66106eabefe19f4f6357c7cfe8165bb9"
S3_KEY, S3_SECRET = "s3-key-not-real", "s3-secret-not-real"


def _nessie(tables=3, broken_load=(), missing_manifest=(), at_ok=True, s3_seen=None):
    """Shapes from live Nessie 0.107.9 (2026-12-14): /api/v2/trees, entries with a paging token, the Iceberg REST
    load, and `main%40<hash>` for a commit on main. The S3 side is a HEAD per manifest list, SigV4-signed."""
    s3_seen = [] if s3_seen is None else s3_seen
    names = [["analytics", f"t{i}"] for i in range(tables)]

    def entry(n):
        return {"type": "ICEBERG_TABLE", "name": {"elements": n},
                "content": {"type": "ICEBERG_TABLE", "metadataLocation": f"s3://warehouse/{n[0]}/{n[1]}/m.json"}}

    def get(path, headers):
        if path == "/api/v2/trees":
            return 200, {"references": [{"type": "BRANCH", "name": "main", "hash": NS_HASH}], "hasMore": False}
        if path.startswith(f"/api/v2/trees/main%40{NS_HASH}/entries") or path.startswith("/api/v2/trees/main/entries"):
            if "%40" in path and not at_ok:  # live: a hash that is not on main
                return 404, {"message": "not found"}
            page2 = "token=p2" in path
            rows = [entry(n) for n in (names[2:] if page2 else names[:2])]
            if not page2:
                rows.append({"type": "NAMESPACE", "name": {"elements": ["analytics"]}})
            return 200, {"entries": rows, "hasMore": not page2 and tables > 2, "token": None if page2 else "p2"}
        if path.startswith("/iceberg/v1/main/namespaces/"):
            t = path.rsplit("/", 1)[1]
            if t in broken_load:
                return 500, {"error": {"message": "cannot read metadata"}}
            return 200, {"metadata-location": "x", "metadata": {"current-snapshot-id": 7, "snapshots": [
                {"snapshot-id": 7, "manifest-list": f"s3://warehouse/analytics/{t}/snap-7.avro"}]}}
        return 404, None

    class S3(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_HEAD(self):
            s3_seen.append((self.path, self.headers.get("Authorization", "")))
            ok = not any(f"/{t}/" in self.path for t in missing_manifest)
            self.send_response(200 if ok else 404)
            self.end_headers()

    s3 = http.server.ThreadingHTTPServer(("127.0.0.1", 0), S3)
    threading.Thread(target=s3.serve_forever, daemon=True).start()
    srv, url = _serve(get, health="/api/v2/config")
    return srv, url, s3, f"http://127.0.0.1:{s3.server_address[1]}"


def test_nessie_every_table_loads_and_its_manifest_list_is_present():
    seen = []
    srv, url, s3, s3url = _nessie(s3_seen=seen)
    try:
        code, out = _run("nessie", url, [S3_KEY, S3_SECRET, s3url])
    finally:
        srv.shutdown()
        s3.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["main_hash"] == NS_HASH
    assert kv["tables"] == "3"  # across both pages; namespaces are not tables
    assert len(kv["table_keys"]) == 12
    assert kv["tables_loaded"] == "3"
    assert kv["manifests_present"] == "3"
    assert seen[0][0] == "/warehouse/analytics/t0/snap-7.avro"
    assert seen[0][1].startswith("AWS4-HMAC-SHA256 Credential=s3-key-not-real/")  # SigV4-signed, the key id only
    assert S3_SECRET not in out


def test_nessie_table_that_does_not_load_or_lost_its_manifest_is_a_fact():
    srv, url, s3, s3url = _nessie(broken_load=("t1",), missing_manifest=("t2",))
    try:
        _, out = _run("nessie", url, [S3_KEY, S3_SECRET, s3url])
    finally:
        srv.shutdown()
        s3.shutdown()
    kv = _kv(out)
    assert kv["tables_loaded"] == "2"
    assert kv["manifests_present"] == "1"


def test_nessie_at_a_hash_lists_live_tables_at_that_commit_without_credentials():
    srv, url, s3, _ = _nessie()
    try:
        out = io.StringIO()
        code = facts.main(["nessie", url, "--wait", "2", "--at", NS_HASH], stdin=io.StringIO(""), stdout=out)
    finally:
        srv.shutdown()
        s3.shutdown()
    assert code == 0
    kv = _kv(out.getvalue())
    assert kv["in_history"] == "yes"
    assert kv["tables"] == "3"
    assert len(kv["table_keys"]) == 12
    assert "tables_loaded" not in kv  # live is only listed at that commit, never loaded


def test_nessie_at_a_hash_not_on_live_main_says_so():
    srv, url, s3, _ = _nessie(at_ok=False)
    try:
        out = io.StringIO()
        facts.main(["nessie", url, "--wait", "2", "--at", NS_HASH], stdin=io.StringIO(""), stdout=out)
    finally:
        srv.shutdown()
        s3.shutdown()
    assert _kv(out.getvalue())["in_history"] == "no"


# ── lakeFS (data mesh) ────────────────────────────────────────────────────────────────────────────────────────────────
LK_KEY, LK_SECRET = "AKIA-lakefs-not-real", "lakefs-secret-not-real"
LK_BODY = b"arrow-bytes-not-real"


def _lakefs(key=LK_KEY, corrupt=()):
    md5 = hashlib.md5(LK_BODY).hexdigest()  # noqa: S324 - lakeFS's own checksum is an MD5
    repos = ["finance", "health"]

    def get(path, headers):
        if headers.get("Authorization") != "Basic " + base64.b64encode(f"{key}:{LK_SECRET}".encode()).decode():
            return 401, {"message": "error authenticating request"}
        p = urllib.parse.urlsplit(path)
        if p.path == "/api/v1/repositories":
            return 200, {"pagination": {"has_more": False}, "results": [
                {"id": r, "default_branch": "main", "storage_namespace": f"s3://datasets/{r}"} for r in repos]}
        for r in repos:
            if p.path == f"/api/v1/repositories/{r}/branches":
                return 200, {"pagination": {"has_more": False}, "results": [{"id": "main", "commit_id": "c1"}]}
            if p.path == f"/api/v1/repositories/{r}/refs/main/objects/ls":
                return 200, {"pagination": {"has_more": True}, "results": [
                    {"path": "arrow/a.arrow", "checksum": md5, "size_bytes": len(LK_BODY)}]}
        return 404, None

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            p = urllib.parse.urlsplit(self.path)
            if p.path == "/_health":
                self.send_response(204)
                self.end_headers()
                return
            for r in repos:
                if p.path == f"/api/v1/repositories/{r}/refs/main/objects":
                    body = b"corrupted" if r in corrupt else LK_BODY
                    self.send_response(200)
                    self.end_headers()
                    self.wfile.write(body)
                    return
            status, body = get(self.path, self.headers)
            data = json.dumps(body).encode() if body is not None else b""
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(data)

    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, f"http://127.0.0.1:{srv.server_address[1]}"


def test_lakefs_real_key_lists_repos_and_branches_and_reads_one_object_per_repo():
    srv, url = _lakefs()
    try:
        code, out = _run("lakefs", url, [LK_KEY, LK_SECRET])
    finally:
        srv.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["repos"] == "2"
    assert len(kv["repo_names"]) == 12
    assert kv["branches"] == "2"
    assert kv["objects_readable"] == "2"
    assert LK_SECRET not in out


def test_lakefs_object_whose_bytes_do_not_match_its_checksum_is_not_readable():
    srv, url = _lakefs(corrupt=("health",))
    try:
        _, out = _run("lakefs", url, [LK_KEY, LK_SECRET])
    finally:
        srv.shutdown()
    assert _kv(out)["objects_readable"] == "1"


def test_lakefs_key_the_restored_db_cannot_decrypt_is_auth_fail():
    srv, url = _lakefs(key="AKIA-other")
    try:
        _, out = _run("lakefs", url, [LK_KEY, LK_SECRET])
    finally:
        srv.shutdown()
    assert out.strip() == "facts: auth=fail:401"


# ── DataHub GMS ───────────────────────────────────────────────────────────────────────────────────────────────────────
# Shapes from live GMS v1.6.0 (2026-12-14): /api/graphql with `Authorization: Basic __datahub_system:<secret>` (raw, not
# base64); searchAcrossEntities facets `_entityType` count every indexed entity per type.
DH_SECRET = "dh-system-secret-not-real"
DH_DATASETS = [("urn:li:dataset:(urn:li:dataPlatform:trino,lake.sales.orders,PROD)", "orders"),
               ("urn:li:dataset:(urn:li:dataPlatform:trino,lake.music.tracks,PROD)", "tracks")]


def _datahub(counts=None, unfindable=(), secret=DH_SECRET, seen=None):
    counts = {"DATASET": 13286, "CHART": 7656, "GLOSSARY_TERM": 618} if counts is None else counts
    seen = [] if seen is None else seen

    def post(path, headers, body):
        if headers.get("Authorization") != f"Basic __datahub_system:{secret}":
            return 401, {"message": "Unauthorized"}
        if path != "/api/graphql":
            return 404, None
        q = json.loads(body)
        inp = q["variables"]["input"]
        seen.append(inp)
        if inp["query"] == "*" and inp.get("count") == 0:
            aggs = [{"value": k, "count": v} for k, v in counts.items()]
            return 200, {"data": {"searchAcrossEntities": {"total": min(sum(counts.values()), 10000),
                                                           "facets": [{"field": "_entityType", "aggregations": aggs}]}}}
        if inp["query"] == "*":  # the sample: datasets from the rebuilt index
            hits = [{"entity": {"urn": u, "name": n}} for u, n in DH_DATASETS] if counts.get("DATASET") else []
            return 200, {"data": {"searchAcrossEntities": {"total": len(hits), "searchResults": hits}}}
        hits = [{"entity": {"urn": u, "name": n}} for u, n in DH_DATASETS if n == inp["query"] and n not in unfindable]
        return 200, {"data": {"searchAcrossEntities": {"total": len(hits), "searchResults": hits}}}

    return _serve(lambda *_: (404, None), post, health="/health")


def test_datahub_index_counts_per_type_and_sampled_datasets_are_found_by_name():
    seen = []
    srv, url = _datahub(seen=seen)
    try:
        code, out = _run("datahub", url, [DH_SECRET])
    finally:
        srv.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["n_dataset"] == "13286" and kv["n_chart"] == "7656" and kv["n_glossaryTerm"] == "618"
    assert kv["n_dashboard"] == "0"          # a known type the index does not hold is 0, never missing
    assert kv["searched"] == "2" and kv["found"] == "2"
    assert {"orders", "tracks"} <= {i["query"] for i in seen}
    assert DH_SECRET not in out


def test_datahub_dataset_its_own_name_does_not_find_is_a_fact():
    srv, url = _datahub(unfindable=("tracks",))
    try:
        _, out = _run("datahub", url, [DH_SECRET])
    finally:
        srv.shutdown()
    kv = _kv(out)
    assert (kv["searched"], kv["found"]) == ("2", "1")


def test_datahub_empty_index_counts_zero_and_samples_nothing():
    srv, url = _datahub(counts={})
    try:
        _, out = _run("datahub", url, [DH_SECRET])
    finally:
        srv.shutdown()
    kv = _kv(out)
    assert kv["n_dataset"] == "0" and kv["searched"] == "0"


def test_datahub_wrong_system_secret_is_auth_fail():
    srv, url = _datahub(secret="other")
    try:
        _, out = _run("datahub", url, [DH_SECRET])
    finally:
        srv.shutdown()
    assert out.strip() == "facts: auth=fail:401"
