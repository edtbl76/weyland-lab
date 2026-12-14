"""Tests for the Unleash, GlitchTip, Langfuse and Superset profiles of scripts/lib/sqlite-restore-rehearsal/facts.py
(B273 / EMA-380, 2026-12-13).

These four are compared with the restored rows, not with live (Langfuse and Unleash sit behind Keycloak sign-in;
GlitchTip and Superset have no credential an agent holds), so what each collector reports has to be something the
restored APP serves, behind its own credential:
  unleash    the admin token lists projects and flags; the `weyland-ship-enabled` deploy gate's state in development
  glitchtip  an event sent with each real DSN is accepted (the key is taken from the DSN, the host never: a DSN names
             live GlitchTip)
  langfuse   each project key pair is accepted; projects, prompts and LLM connections are listed through it
  superset   a sign-in, the object counts, and every saved database connection read back (each read decrypts the
             connection with the restored secret key)
Response shapes are copied from the live APIs (Unleash 8.0.1, Langfuse 3.227, GlitchTip 6.2), observed 2026-12-13.
"""
import base64
import json
import os
import sys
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


def _langfuse(pairs=None, prompts=150):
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
