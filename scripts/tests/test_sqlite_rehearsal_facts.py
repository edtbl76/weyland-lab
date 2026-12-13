"""Tests for scripts/lib/sqlite-restore-rehearsal/facts.py (B273 / EMA-380, 2026-12-12).

facts.py asks an app's OWN API what state it is serving and prints one `facts:` line. The rehearsal runs it twice, once
against live and once against the restored copy, and compares the lines, so the decisions here are what it may report:
an unaccepted credential is `auth=fail:<status>` (never facts from an anonymous view), an app that never answers its
health check is `start=fail`, the credential is never printed, and the facts cover every page of a paged list.
The fake server's response shapes are copied from the live Woodpecker v3 API (2026-12-12).
"""
import http.server
import io
import json
import os
import sys
import threading

import pytest

LIB = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "lib", "sqlite-restore-rehearsal")
sys.path.insert(0, LIB)

import facts  # noqa: E402

TOKEN = "tok-abc123-not-a-real-token"


def _serve(routes, token=TOKEN, header="Authorization", scheme="Bearer "):
    """routes: path (with query) -> JSON body. Woodpecker checks `Authorization: Bearer <token>`; Bifrost checks
    `X-Bifrost-Setup-Token: <token>` and answers /health, as the live 2.5 does (observed 2026-12-12)."""

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            if self.path in ("/healthz", "/health"):
                self.send_response(204)
                self.end_headers()
                return
            if self.headers.get(header) != f"{scheme}{token}":
                self.send_response(401)
                self.end_headers()
                return
            if self.path not in routes:
                self.send_response(404)
                self.end_headers()
                return
            body = json.dumps(routes[self.path]).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(body)

    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, f"http://127.0.0.1:{srv.server_address[1]}"


WOODPECKER = {
    "/api/user": {"id": 1, "login": "edtbl76"},
    # /api/user/repos IGNORES paging (live: page=2 returns the same 8 repos), so it is fetched once, unpaged
    "/api/user/repos": [{"id": 2, "full_name": "edtbl76/weyland-lab"}, {"id": 5, "full_name": "edtbl76/freejack"}],
    # secrets and cron ARE paged, and an empty page is JSON null, not [] (live, 2026-12-12)
    "/api/repos/2/secrets?page=1&perPage=50": [{"name": "sonar_token"}, {"name": "github_token"}],
    "/api/repos/2/secrets?page=2&perPage=50": None,
    "/api/repos/5/secrets?page=1&perPage=50": None,
    "/api/repos/2/cron?page=1&perPage=50": [{"id": 1, "name": "nightly"}],
    "/api/repos/2/cron?page=2&perPage=50": None,
    "/api/repos/5/cron?page=1&perPage=50": None,
}


# Bifrost 2.5 admin API, shapes observed live 2026-12-12 (counts trimmed): lists carry their own totals
BIFROST = {
    "/api/providers": {"providers": [{"name": "anthropic"}, {"name": "ollama"}], "total": 2},
    "/api/governance/virtual-keys": {"virtual_keys": [{"name": "dify"}], "count": 1, "total_count": 1, "limit": 1},
    "/api/mcp/clients": {"clients": [{"config": {"name": "Agent_Memory"}}, {"config": {"name": "Jam"}}],
                         "count": 2, "total_count": 2, "limit": 25},
}


def _serve_bifrost(routes=BIFROST, token=TOKEN):
    return _serve(routes, token=token, header="X-Bifrost-Setup-Token", scheme="")


def _run(app, url, token=TOKEN, wait=2):
    out = io.StringIO()
    code = facts.main([app, url, "--wait", str(wait)], stdin=io.StringIO(token + "\n"), stdout=out)
    return code, out.getvalue()


def test_woodpecker_facts_from_its_api():
    srv, url = _serve(WOODPECKER)
    try:
        code, out = _run("woodpecker", url)
    finally:
        srv.shutdown()
    assert code == 0
    line = out.strip()
    assert line.startswith("facts: auth=ok ")
    kv = dict(p.split("=", 1) for p in line[len("facts: "):].split())
    assert kv["user"] == "edtbl76"
    assert kv["repos"] == "2"
    assert kv["secrets"] == "2"
    assert kv["crons"] == "1"
    assert len(kv["secret_names"]) == 12  # a digest of the sorted repo/secret names, so a swapped name is caught


def test_secret_digest_changes_when_a_name_changes():
    routes = dict(WOODPECKER)
    routes["/api/repos/2/secrets?page=1&perPage=50"] = [{"name": "sonar_token"}, {"name": "other"}]
    a, url_a = _serve(WOODPECKER)
    b, url_b = _serve(routes)
    try:
        _, out_a = _run("woodpecker", url_a)
        _, out_b = _run("woodpecker", url_b)
    finally:
        a.shutdown()
        b.shutdown()
    assert out_a != out_b


def test_an_unaccepted_token_is_auth_fail_with_the_status_and_nothing_else():
    srv, url = _serve(WOODPECKER, token="the-restored-db-knows-another-user")
    try:
        code, out = _run("woodpecker", url)
    finally:
        srv.shutdown()
    assert code == 0  # a verdict is the shell's job; facts.py reports
    assert out.strip() == "facts: auth=fail:401"


def test_the_token_is_never_printed():
    srv, url = _serve(WOODPECKER)
    try:
        _, ok_out = _run("woodpecker", url)
    finally:
        srv.shutdown()
    srv, url = _serve(WOODPECKER, token="other")
    try:
        _, fail_out = _run("woodpecker", url)
    finally:
        srv.shutdown()
    assert TOKEN not in ok_out + fail_out


def test_an_app_that_never_answers_health_is_start_fail():
    code, out = _run("woodpecker", "http://127.0.0.1:9", wait=1)  # port 9 (discard): nothing listens
    assert code == 0
    assert out.strip() == "facts: start=fail"


def test_a_list_longer_than_one_page_is_counted_in_full():
    routes = dict(WOODPECKER)
    routes["/api/repos/2/secrets?page=1&perPage=50"] = [{"name": f"s{i:02d}"} for i in range(50)]
    routes["/api/repos/2/secrets?page=2&perPage=50"] = [{"name": "s50"}]
    routes["/api/repos/2/secrets?page=3&perPage=50"] = None
    srv, url = _serve(routes)
    try:
        _, out = _run("woodpecker", url)
    finally:
        srv.shutdown()
    assert " secrets=51 " in out


def test_an_unexpected_api_error_is_reported_not_swallowed():
    routes = dict(WOODPECKER)
    del routes["/api/repos/2/cron?page=1&perPage=50"]  # the fake answers 404
    srv, url = _serve(routes)
    try:
        code, out = _run("woodpecker", url)
    finally:
        srv.shutdown()
    assert code == 0
    assert out.strip().startswith("facts: error=HTTPError:404")


def test_an_empty_token_is_refused_exit_2():
    code = facts.main(["woodpecker", "http://127.0.0.1:9"], stdin=io.StringIO("\n"), stdout=io.StringIO())
    assert code == 2


def test_an_unknown_app_is_refused_exit_2():
    code = facts.main(["nope", "http://127.0.0.1:9"], stdin=io.StringIO("x\n"), stdout=io.StringIO())
    assert code == 2


def test_bifrost_facts_from_its_admin_api():
    srv, url = _serve_bifrost()
    try:
        code, out = _run("bifrost", url)
    finally:
        srv.shutdown()
    assert code == 0
    kv = dict(p.split("=", 1) for p in out.strip()[len("facts: "):].split())
    assert kv["auth"] == "ok"
    assert (kv["providers"], kv["virtual_keys"], kv["mcp_clients"]) == ("2", "1", "2")
    assert {"provider_names", "vk_names", "mcp_names"} <= kv.keys()


def test_bifrost_refuses_a_wrong_setup_token():
    srv, url = _serve_bifrost(token="another")
    try:
        _, out = _run("bifrost", url)
    finally:
        srv.shutdown()
    assert out.strip() == "facts: auth=fail:401"


def test_a_list_cut_short_by_its_page_limit_is_an_error_not_a_smaller_count():
    routes = dict(BIFROST)
    routes["/api/mcp/clients"] = {"clients": [{"config": {"name": "a"}}], "count": 1, "total_count": 30, "limit": 1}
    srv, url = _serve_bifrost(routes)
    try:
        _, out = _run("bifrost", url)
    finally:
        srv.shutdown()
    assert out.strip().startswith("facts: error=")
    assert "1_of_30" in out


def test_the_credential_can_come_from_an_env_var_where_it_already_lives(monkeypatch):
    # live Bifrost is read from inside weyland-guard, which holds BIFROST_SETUP_TOKEN: the token never leaves the cluster
    monkeypatch.setenv("REHEARSAL_TEST_TOKEN", TOKEN)
    srv, url = _serve_bifrost()
    try:
        out = io.StringIO()
        code = facts.main(["bifrost", url, "--wait", "2", "--token-env", "REHEARSAL_TEST_TOKEN"],
                          stdin=io.StringIO(""), stdout=out)
    finally:
        srv.shutdown()
    assert code == 0
    assert out.getvalue().startswith("facts: auth=ok ")


def test_a_named_token_env_that_is_empty_is_refused_exit_2(monkeypatch):
    monkeypatch.delenv("REHEARSAL_TEST_TOKEN", raising=False)
    code = facts.main(["bifrost", "http://127.0.0.1:9", "--token-env", "REHEARSAL_TEST_TOKEN"],
                      stdin=io.StringIO("ignored\n"), stdout=io.StringIO())
    assert code == 2


# Uptime Kuma 1.23 has no read API without a login session; its proof is that the restored Kuma ACCEPTS the push
# tokens the lab's jobs use (scripts/.env KUMA_*_PUSH_URL), one per stdin line. Observed shapes (1.23.17): an active push
# monitor answers {"ok": true}; an unknown or paused one 404s with {"ok": false, "msg": "Monitor not found or not active."}.
def _serve_kuma(known):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            path = self.path.split("?", 1)[0]
            if path == "/":
                code, body = 200, b"<html></html>"
            elif path.startswith("/api/push/"):
                ok = path[len("/api/push/"):] in known
                code = 200 if ok else 404
                body = json.dumps({"ok": True} if ok else {"ok": False, "msg": "Monitor not found or not active."}).encode()
            else:
                code, body = 404, b""
            self.send_response(code)
            self.end_headers()
            self.wfile.write(body)

    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, f"http://127.0.0.1:{srv.server_address[1]}"


def _run_lines(app, url, lines, wait=2):
    out = io.StringIO()
    code = facts.main([app, url, "--wait", str(wait)], stdin=io.StringIO("\n".join(lines) + "\n"), stdout=out)
    return code, out.getvalue()


PUSH_URLS = [f"https://uptime-kuma.weyland.lab/api/push/tok{i}?status=up&msg=OK&ping=" for i in range(3)]


def test_kuma_counts_the_push_tokens_the_restored_kuma_accepts():
    srv, url = _serve_kuma({"tok0", "tok1", "tok2"})
    try:
        code, out = _run_lines("uptime-kuma", url, PUSH_URLS)
    finally:
        srv.shutdown()
    assert code == 0
    assert out.strip() == "facts: auth=ok pushes=3 accepted=3"


def test_kuma_reports_a_token_the_restored_kuma_does_not_know():
    srv, url = _serve_kuma({"tok0"})
    try:
        _, out = _run_lines("uptime-kuma", url, PUSH_URLS)
    finally:
        srv.shutdown()
    assert out.strip() == "facts: auth=ok pushes=3 accepted=1"


def test_kuma_pushes_go_to_the_restored_app_never_to_the_url_in_the_token_line():
    # the .env lines name LIVE Kuma; only the token is taken from them, so a rehearsal can never push to live
    srv, url = _serve_kuma({"tok0", "tok1", "tok2"})
    try:
        _, out = _run_lines("uptime-kuma", url, ["https://live.invalid/api/push/tok0?status=up", "tok1", "tok2"])
    finally:
        srv.shutdown()
    assert out.strip() == "facts: auth=ok pushes=3 accepted=3"


def test_kuma_with_no_tokens_is_refused_exit_2():
    code = facts.main(["uptime-kuma", "http://127.0.0.1:9"], stdin=io.StringIO("\n"), stdout=io.StringIO())
    assert code == 2


def test_the_push_tokens_are_never_printed():
    srv, url = _serve_kuma({"tok0"})
    try:
        _, out = _run_lines("uptime-kuma", url, PUSH_URLS)
    finally:
        srv.shutdown()
    assert "tok1" not in out and "tok0" not in out


# Open WebUI 0.12, shapes observed live 2026-12-12 (counts trimmed). The admin key is looked up in the database, so a
# restored copy that lost it answers 401; file CONTENT is served from the restored uploads/ archive, not the database.
OPEN_WEBUI = {
    "/api/v1/users/all": {"users": [{"id": "u1"}, {"id": "u2"}], "total": 2},
    "/api/v1/chats/all/db": [{"id": "c1"}, {"id": "c2"}, {"id": "c3"}],
    "/api/v1/models/all": [{"id": "lab-recall"}, {"id": "guarded"}],
    "/ollama/config": {"ENABLE_OLLAMA_API": True, "OLLAMA_BASE_URLS": ["http://ollama:11434"], "OLLAMA_API_CONFIGS": {}},
    "/api/v1/configs/tool_servers": {"TOOL_SERVER_CONNECTIONS": [{"url": "a"}, {"url": "b"}]},
    "/api/v1/files/": {"items": [{"id": "f1"}], "total": 1},
    "/api/v1/files/f1/content": "binary-ish",
}


def test_open_webui_facts_include_readable_file_content():
    srv, url = _serve(OPEN_WEBUI)
    try:
        code, out = _run("open-webui", url)
    finally:
        srv.shutdown()
    assert code == 0
    kv = dict(p.split("=", 1) for p in out.strip()[len("facts: "):].split())
    assert kv["auth"] == "ok"
    assert (kv["users"], kv["chats"], kv["models"], kv["tool_servers"], kv["files"], kv["files_readable"]) == \
        ("2", "3", "2", "2", "1", "1")
    assert {"model_ids", "ollama_urls"} <= kv.keys()


def test_open_webui_a_file_whose_content_is_gone_is_counted_unreadable():
    routes = dict(OPEN_WEBUI)
    del routes["/api/v1/files/f1/content"]  # the row restored, the uploads/ archive did not
    srv, url = _serve(routes)
    try:
        _, out = _run("open-webui", url)
    finally:
        srv.shutdown()
    assert " files=1 " in out and " files_readable=0" in out


def test_open_webui_an_unknown_key_is_auth_fail():
    srv, url = _serve(OPEN_WEBUI, token="a-key-the-restored-db-does-not-have")
    try:
        _, out = _run("open-webui", url)
    finally:
        srv.shutdown()
    assert out.strip() == "facts: auth=fail:401"
