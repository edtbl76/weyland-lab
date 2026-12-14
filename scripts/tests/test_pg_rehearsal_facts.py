"""Tests for the core-Postgres app profiles in scripts/lib/sqlite-restore-rehearsal/facts.py (B273 / EMA-380, 2026-12-13).

scripts/pg-app-restore-rehearsal.sh runs facts.py against live and against LiteLLM, MLflow or Keycloak restored from
the nightly core dump, and compares the lines. The decisions pinned here: a refused credential is `auth=fail:<status>`
(a LiteLLM master key, a Keycloak admin sign-in), a virtual key the restored LiteLLM does not know lowers `accepted`
instead of aborting, an MLflow gateway chat that fails is a fact (`chat=fail:<code>`), never an exception, a list cut
short by paging is an error, and no credential or client secret is ever printed (Keycloak secrets only as a 12-hex
fingerprint). The fake server's response shapes are copied from the live APIs (LiteLLM v1.93, MLflow 3.x gateway,
Keycloak 26.1), observed 2026-12-13.
"""
import hashlib
import http.server
import io
import json
import os
import sys
import threading
import urllib.parse

LIB = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "lib", "sqlite-restore-rehearsal")
sys.path.insert(0, LIB)

import facts  # noqa: E402

MASTER = "sk-master-not-real"
VK_A = "sk-vk-a-not-real"
VK_B = "sk-vk-b-not-real"
KC_USER = "admin-not-real"
KC_PASS = "pw-not-real-123"
KC_TOKEN = "kc-access-token-not-real"


def _kv(out: str) -> dict:
    line = out.strip()
    assert line.startswith("facts: auth=ok "), line
    return dict(p.split("=", 1) for p in line[len("facts: "):].split())


def _fp(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()[:12]


def _serve(get, post=None, health="/health"):
    """get / post: callable(path, headers[, body]) -> (status, json-able body). `health` always answers 200."""

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def _reply(self, status, body):
            data = json.dumps(body).encode() if body is not None else b""
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            if self.path == health:
                return self._reply(200, {"status": "ok"})
            return self._reply(*get(self.path, self.headers))

        def do_POST(self):
            body = self.rfile.read(int(self.headers.get("Content-Length") or 0)).decode()
            return self._reply(*(post or (lambda *_: (404, None)))(self.path, self.headers, body))

    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, f"http://127.0.0.1:{srv.server_address[1]}"


def _run(app, url, lines, wait=2):
    out = io.StringIO()
    code = facts.main([app, url, "--wait", str(wait)], stdin=io.StringIO("".join(f"{x}\n" for x in lines)), stdout=out)
    return code, out.getvalue()


# ── LiteLLM ───────────────────────────────────────────────────────────────────────────────────────────────────────────
LITELLM_KEYS = {VK_A: {"key_alias": "dify", "models": ["wl-local", "wl-judge"]},
                VK_B: {"key_alias": "ojay-floyd", "models": ["wl-private-rag"]}}


def _litellm(keys=None, total=None, master=MASTER):
    keys = LITELLM_KEYS if keys is None else keys

    def get(path, headers):
        auth = headers.get("Authorization", "")
        if path.startswith("/key/list"):
            if auth != f"Bearer {master}":
                return 401, {"error": {"message": "Authentication Error", "code": "401"}}
            listed = [{"key_alias": v["key_alias"], "blocked": None} for v in keys.values()]
            return 200, {"keys": listed, "total_count": len(listed) if total is None else total,
                         "current_page": 1, "total_pages": 1}
        if path == "/key/info":
            tok = auth[len("Bearer "):]
            if tok not in keys:  # live: an unknown key is 401 (a key the database does not hold)
                return 401, {"error": {"message": "Authentication Error, Invalid proxy server token", "code": "401"}}
            return 200, {"key": "sk-...", "info": dict(keys[tok], blocked=None)}
        return 404, None

    return _serve(get, health="/health/liveliness")


def test_litellm_master_key_lists_every_key_and_each_virtual_key_is_accepted():
    srv, url = _litellm()
    try:
        code, out = _run("litellm", url, [MASTER, VK_A, VK_B])
    finally:
        srv.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["keys"] == "2"
    assert kv["vks"] == "2"
    assert kv["accepted"] == "2"
    assert len(kv["key_aliases"]) == 12
    assert len(kv["vk_access"]) == 12  # alias + models of each accepted key, so a changed model list is caught
    for secret in (MASTER, VK_A, VK_B):
        assert secret not in out


def test_litellm_virtual_key_unknown_to_the_restored_db_lowers_accepted():
    srv, url = _litellm(keys={VK_A: LITELLM_KEYS[VK_A]})
    try:
        _, out = _run("litellm", url, [MASTER, VK_A, VK_B])
    finally:
        srv.shutdown()
    kv = _kv(out)
    assert kv["vks"] == "2"
    assert kv["accepted"] == "1"


def test_litellm_wrong_master_key_is_auth_fail():
    srv, url = _litellm(master="sk-other")
    try:
        _, out = _run("litellm", url, [MASTER, VK_A])
    finally:
        srv.shutdown()
    assert out.strip() == "facts: auth=fail:401"


def test_litellm_key_list_cut_short_is_an_error():
    srv, url = _litellm(total=40)
    try:
        _, out = _run("litellm", url, [MASTER, VK_A, VK_B])
    finally:
        srv.shutdown()
    assert out.startswith("facts: error=")
    assert "/key/list" in out


def test_litellm_vk_access_digest_changes_when_a_key_loses_a_model():
    changed = {VK_A: {"key_alias": "dify", "models": ["wl-local"]}, VK_B: LITELLM_KEYS[VK_B]}
    a, url_a = _litellm()
    b, url_b = _litellm(keys=changed)
    try:
        _, out_a = _run("litellm", url_a, [MASTER, VK_A, VK_B])
        _, out_b = _run("litellm", url_b, [MASTER, VK_A, VK_B])
    finally:
        a.shutdown()
        b.shutdown()
    assert _kv(out_a)["vk_access"] != _kv(out_b)["vk_access"]


# ── MLflow ────────────────────────────────────────────────────────────────────────────────────────────────────────────
# artifacts, as live serves them (2026-12-14): runs searched earliest first; a listing is files and dirs (one level);
# /get-artifact returns the bytes, 500 when the store does not have them
ARTIFACTS = {"2": [("r-old", []), ("r-new", [{"path": "eval.json", "is_dir": False, "file_size": 30}])],
             "5": [("r5", [{"path": "model", "is_dir": True}])]}
INSIDE = {("r5", "model"): [{"path": "model/model.pkl", "is_dir": False, "file_size": 3061071875},
                            {"path": "model/conda.yaml", "is_dir": False, "file_size": 159}]}


def _mlflow(chat_status=200, chat_text="OK", experiments=30, page_token=None, store=True, seen=None):
    seen = [] if seen is None else seen

    def get(path, _headers):
        p = urllib.parse.urlsplit(path)
        args = dict(urllib.parse.parse_qsl(p.query))
        if p.path == "/api/2.0/mlflow/artifacts/list":
            if "path" in args:
                return 200, {"files": INSIDE.get((args["run_id"], args["path"]), [])}
            files = next((f for runs in ARTIFACTS.values() for r, f in runs if r == args["run_id"]), [])
            return 200, ({"files": files} if files else {})
        if p.path == "/get-artifact":
            seen.append(args["path"])
            return (200, f"bytes of {args['path']}") if store else (500, None)
        if path.startswith("/api/2.0/mlflow/registered-models/search"):
            return 200, {"registered_models": [{"name": "m1"}, {"name": "m2"}]}
        if path == "/api/3.0/mlflow/gateway/endpoints/list":
            return 200, {"endpoints": [{"name": "ollama-qwen25-7b"}, {"name": "together-llama"}]}
        if path == "/api/3.0/mlflow/gateway/secrets/list":
            return 200, {"secrets": [{"secret_name": "ollama-local", "provider": "ollama"},
                                     {"secret_name": "together", "provider": "togetherai"}]}
        return 404, None

    def post(path, _headers, body):
        if path == "/api/2.0/mlflow/runs/search":
            req = json.loads(body)
            assert req["order_by"] == ["attributes.start_time ASC"]  # the earliest runs: new runs do not shift it
            exp = req["experiment_ids"][0]
            return 200, {"runs": [{"info": {"run_id": r}} for r, _ in ARTIFACTS.get(exp, [])]}
        if path == "/api/2.0/mlflow/experiments/search":
            out = {"experiments": [{"name": f"e{i}", "experiment_id": str(i)} for i in range(experiments)]}
            if page_token:
                out["next_page_token"] = page_token
            return 200, out
        if path == "/gateway/mlflow/v1/chat/completions":
            req = json.loads(body)
            assert req["model"] == "ollama-qwen25-7b"
            if chat_status != 200:  # live, wrong KEK: 400 {"error_code": ..., "message": "Failed to decrypt secret"}
                return chat_status, {"error_code": "INVALID_PARAMETER_VALUE", "message": "Failed to decrypt secret"}
            return 200, {"choices": [{"message": {"role": "assistant", "content": chat_text}}]}
        return 404, None

    return _serve(get, post)


def test_mlflow_facts_and_a_real_gateway_chat():
    srv, url = _mlflow()
    try:
        code, out = _run("mlflow", url, [])
    finally:
        srv.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["experiments"] == "30"
    assert kv["registered_models"] == "2"
    assert kv["endpoints"] == "2"
    assert kv["secrets"] == "2"
    assert len(kv["endpoint_names"]) == 12
    assert len(kv["secret_names"]) == 12
    assert kv["chat"] == "ok"


def test_mlflow_one_artifact_per_experiment_that_has_any_is_read_back():
    seen = []
    srv, url = _mlflow(seen=seen)
    try:
        _, out = _run("mlflow", url, [])
    finally:
        srv.shutdown()
    kv = _kv(out)
    assert kv["artifact_experiments"] == "2"   # 2 and 5; the other 28 have none
    assert kv["artifacts_read"] == "2"
    assert len(kv["artifact_files"]) == 12
    assert seen == ["eval.json", "model/conda.yaml"]   # the first run that has one; the smallest file, never the 3 GB


def test_mlflow_artifact_the_store_does_not_have_is_counted_not_read():
    srv, url = _mlflow(store=False)
    try:
        _, out = _run("mlflow", url, [])
    finally:
        srv.shutdown()
    kv = _kv(out)
    assert kv["artifact_experiments"] == "2"
    assert kv["artifacts_read"] == "0"


def test_mlflow_chat_that_cannot_decrypt_its_secret_is_a_fact_not_a_crash():
    srv, url = _mlflow(chat_status=400)
    try:
        _, out = _run("mlflow", url, [])
    finally:
        srv.shutdown()
    assert _kv(out)["chat"] == "fail:400"


def test_mlflow_empty_chat_answer_is_not_ok():
    srv, url = _mlflow(chat_text="  ")
    try:
        _, out = _run("mlflow", url, [])
    finally:
        srv.shutdown()
    assert _kv(out)["chat"] == "fail:empty"


def test_mlflow_more_experiments_than_one_page_is_an_error():
    srv, url = _mlflow(page_token="tok2")
    try:
        _, out = _run("mlflow", url, [])
    finally:
        srv.shutdown()
    assert out.startswith("facts: error=")
    assert "experiments" in out


# ── Keycloak ──────────────────────────────────────────────────────────────────────────────────────────────────────────
KC_SECRETS = {"grafana": "g-secret-not-real", "open-webui": "o-secret-not-real", "datahub": "d-secret-not-real"}


def _keycloak(password=KC_PASS, secrets=None, users=1):
    secrets = KC_SECRETS if secrets is None else secrets
    clients = {
        "master": [{"id": "m1", "clientId": "admin-cli", "publicClient": True}],
        "weyland": [{"id": f"w-{c}", "clientId": c, "publicClient": False, "clientAuthenticatorType": "client-secret"}
                    for c in secrets] + [{"id": "w-account", "clientId": "account", "publicClient": True}],
    }

    def get(path, headers):
        if headers.get("Authorization") != f"Bearer {KC_TOKEN}":
            return 401, {"error": "HTTP 401 Unauthorized"}
        if path == "/admin/realms":
            return 200, [{"realm": "master"}, {"realm": "weyland"}]
        for realm, cl in clients.items():
            if path == f"/admin/realms/{realm}/users/count":
                return 200, users
            if path == f"/admin/realms/{realm}/clients?max=1000":
                return 200, cl
            for c in cl:
                if path == f"/admin/realms/{realm}/clients/{c['id']}/client-secret":
                    return 200, {"type": "secret", "value": secrets[c["clientId"]]}
        return 404, None

    def post(path, _headers, body):
        if path != "/realms/master/protocol/openid-connect/token":
            return 404, None
        form = urllib.parse.parse_qs(body)
        assert form["client_id"] == ["admin-cli"] and form["grant_type"] == ["password"]
        if form.get("username") != [KC_USER] or form.get("password") != [password]:
            return 401, {"error": "invalid_grant", "error_description": "Invalid user credentials"}
        return 200, {"access_token": KC_TOKEN, "token_type": "Bearer"}

    return _serve(get, post, health="/realms/master")


def test_keycloak_admin_sign_in_and_realm_facts():
    srv, url = _keycloak()
    try:
        code, out = _run("keycloak", url, [KC_USER, KC_PASS])
    finally:
        srv.shutdown()
    assert code == 0
    kv = _kv(out)
    assert kv["realms"] == "2"
    assert kv["users"] == "2"  # 1 per realm, summed
    assert kv["clients"] == "5"
    assert len(kv["client_ids"]) == 12
    assert kv["confidential"] == "3"
    assert kv["client_secrets"] == hashlib.sha256(
        "\n".join(sorted(f"weyland/{c}:{s}" for c, s in KC_SECRETS.items())).encode()).hexdigest()[:12]
    assert kv["secret_grafana"] == _fp(KC_SECRETS["grafana"])  # compared with the sealed Secret by the script
    assert kv["secret_open-webui"] == _fp(KC_SECRETS["open-webui"])
    for secret in (KC_PASS, KC_TOKEN, *KC_SECRETS.values()):
        assert secret not in out


def test_keycloak_refused_sign_in_is_auth_fail():
    srv, url = _keycloak(password="something-else")
    try:
        _, out = _run("keycloak", url, [KC_USER, KC_PASS])
    finally:
        srv.shutdown()
    assert out.strip() == "facts: auth=fail:401"


def test_keycloak_changed_client_secret_changes_the_digest():
    other = dict(KC_SECRETS, datahub="rotated")
    a, url_a = _keycloak()
    b, url_b = _keycloak(secrets=other)
    try:
        _, out_a = _run("keycloak", url_a, [KC_USER, KC_PASS])
        _, out_b = _run("keycloak", url_b, [KC_USER, KC_PASS])
    finally:
        a.shutdown()
        b.shutdown()
    assert _kv(out_a)["client_secrets"] != _kv(out_b)["client_secrets"]


def test_keycloak_needs_a_username_and_a_password():
    srv, url = _keycloak()
    try:
        code, out = _run("keycloak", url, [KC_USER])
    finally:
        srv.shutdown()
    assert out.startswith("facts: error=")
    assert "password" in out
