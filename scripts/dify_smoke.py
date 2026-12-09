"""Dify in-cluster smoke test (B161, 2026-12-09). Runbook: docs/runbooks/dify.md § Smoke test.

Every external path to Dify sits behind Keycloak forward-auth and there is no NodePort, so this runs INSIDE the api pod
(`scripts/dify-smoke.sh` pipes it in) and calls the in-cluster Service `http://dify.dify.svc`, the same nginx proxy the
browser reaches. One run proves, in order:

  1. login     console login (Postgres accounts, Valkey session, the api)
  2. app       the app `weyland-smoke` exists (its definition: scripts/dify-apps/weyland-smoke.yml)
  3. chat      one blocking Chatflow message through the Service API: workflow engine, plugin daemon (the model
               provider is a plugin), a decrypted provider credential (the tenant key in the `dify` bucket), LiteLLM,
               Ollama. It needs a real answer and > 0 tokens, not just HTTP 200.
  4. files     upload a file and read it back byte for byte (MinIO bucket `dify`)
  5. cleanup   delete the conversation it made

Input on stdin: line 1 the admin email, line 2 the admin password, then (with --install only) the app's YAML. Nothing
secret is ever printed. Prints `dify-smoke: OK ...` and exits 0, or `dify-smoke: FAIL <step>: <reason>` and exits 1.

`--install` imports and publishes `weyland-smoke` from its YAML when it is missing (a rebuilt or restored Dify) and
makes its API key. A plain run never creates anything but the conversation it deletes and one 13-byte file: a missing
app is a failure, because after a restore it means lost data.
"""
import base64
import sys
import time

BASE = "http://dify.dify.svc"
APP_NAME = "weyland-smoke"
USER = "weyland-smoke"
QUERY = "Say hello."
CHAT_TIMEOUT_S = 180  # a cold wl-local model took 40 s on 2026-12-09


class SmokeFail(Exception):
    """A check failed; the message says why."""


def _message(body) -> str:
    if isinstance(body, dict):
        return " ".join(str(body[k]) for k in ("code", "message") if body.get(k))
    return str(body)[:200]


def check_login(status: int, cookies: dict) -> dict:
    if status != 200:
        raise SmokeFail(f"console login answered HTTP {status}")
    for name in ("access_token", "csrf_token"):
        if not cookies.get(name):
            raise SmokeFail(f"console login set no {name} cookie")
    return {"Authorization": "Bearer " + cookies["access_token"], "X-CSRF-Token": cookies["csrf_token"]}


def find_app(apps: dict, name: str) -> str:
    data = apps.get("data") if isinstance(apps, dict) else None
    if not isinstance(data, list):
        raise SmokeFail(f"the app list has no data: {_message(apps)}")
    ids = [a["id"] for a in data if a.get("name") == name]
    if not ids:
        raise SmokeFail(f"no app named '{name}'; import it with: dify-smoke.sh --install")
    if len(ids) > 1:
        raise SmokeFail(f"{len(ids)} apps named '{name}'; delete the extra ones")
    return ids[0]


def check_chat(status: int, body: dict) -> dict:
    if status != 200:
        raise SmokeFail(f"chat-messages answered HTTP {status}: {_message(body)}")
    if not str(body.get("answer") or "").strip():
        raise SmokeFail("HTTP 200 but an empty answer")
    usage = (body.get("metadata") or {}).get("usage") or {}
    tokens = int(usage.get("total_tokens") or 0)
    if tokens <= 0:
        raise SmokeFail("HTTP 200 but 0 tokens used: no model answered")
    if not body.get("conversation_id"):
        raise SmokeFail("the answer carries no conversation_id")
    return {"total_tokens": tokens, "latency": float(usage.get("latency") or 0.0),
            "conversation_id": body["conversation_id"]}


def check_upload(status: int, body: dict) -> str:
    if status != 201:
        raise SmokeFail(f"files/upload answered HTTP {status}: {_message(body)}")
    url = body.get("source_url") if isinstance(body, dict) else None
    if not url:
        raise SmokeFail("the upload returned no source_url to read it back from")
    return url


def check_readback(status: int, got: bytes, sent: bytes) -> None:
    if status != 200:
        raise SmokeFail(f"reading the uploaded file back answered HTTP {status}")
    if got != sent:
        raise SmokeFail(f"the file read back ({len(got)} bytes) and the one sent ({len(sent)} bytes) differ")


# --- the run (needs httpx, which the dify-api image has) ----------------------------------------------------------

def _json(r):
    try:
        return r.json()
    except ValueError:
        return {"message": r.text[:200]}


def _install(c, h, dsl: str) -> None:
    apps = _json(c.get("/console/api/apps", params={"page": 1, "limit": 100, "name": APP_NAME}, headers=h))
    try:
        app_id = find_app(apps, APP_NAME)
        print(f"install: {APP_NAME} already exists ({app_id})")
    except SmokeFail as e:
        if "no app named" not in str(e):
            raise
        r = c.post("/console/api/apps/imports", json={"mode": "yaml-content", "yaml_content": dsl}, headers=h)
        body = _json(r)
        if r.status_code != 200 or body.get("status") != "completed" or not body.get("app_id"):
            raise SmokeFail(f"import answered HTTP {r.status_code}: {body.get('status')} {body.get('error')}")
        app_id = body["app_id"]
        print(f"install: imported {APP_NAME} ({app_id})")
    r = c.post(f"/console/api/apps/{app_id}/workflows/publish", json={}, headers=h)
    if r.status_code != 200:
        raise SmokeFail(f"publish answered HTTP {r.status_code}: {_message(_json(r))}")
    print("install: published")


def _api_key(c, h, app_id: str, create: bool) -> str:
    keys = _json(c.get(f"/console/api/apps/{app_id}/api-keys", headers=h)).get("data") or []
    if not keys and create:
        r = c.post(f"/console/api/apps/{app_id}/api-keys", headers=h)
        if r.status_code != 201:
            raise SmokeFail(f"creating the API key answered HTTP {r.status_code}")
        keys = _json(c.get(f"/console/api/apps/{app_id}/api-keys", headers=h)).get("data") or []
    if not keys or not keys[0].get("token"):
        raise SmokeFail(f"'{APP_NAME}' has no API key; make one with: dify-smoke.sh --install")
    return keys[0]["token"]


def run(argv: list, stdin: str) -> int:
    import httpx

    install = "--install" in argv
    lines = stdin.split("\n", 2)
    if len(lines) < 2 or not lines[0] or not lines[1]:
        print("dify-smoke: FAIL input: stdin must hold the admin email and password, one per line")
        return 1
    email, password = lines[0], lines[1]
    dsl = lines[2] if len(lines) > 2 else ""
    if install and "kind: app" not in dsl:
        print("dify-smoke: FAIL input: --install needs the app's YAML on stdin after the password")
        return 1

    step = "login"
    try:
        with httpx.Client(base_url=BASE, timeout=30) as c:
            r = c.post("/console/api/login", json={
                "email": email, "password": base64.b64encode(password.encode()).decode(), "remember_me": False})
            h = check_login(r.status_code, dict(c.cookies))

            if install:
                step = "install"
                _install(c, h, dsl)

            step = "app"
            app_id = find_app(_json(c.get("/console/api/apps", params={"page": 1, "limit": 100, "name": APP_NAME},
                                          headers=h)), APP_NAME)
            key = {"Authorization": "Bearer " + _api_key(c, h, app_id, create=install)}

            step = "chat"
            t0 = time.monotonic()
            r = c.post("/v1/chat-messages", headers=key, timeout=CHAT_TIMEOUT_S, json={
                "inputs": {}, "query": QUERY, "response_mode": "blocking", "user": USER})
            chat = check_chat(r.status_code, _json(r))
            wall = time.monotonic() - t0

            step = "files"
            sent = f"weyland smoke {int(time.time())}".encode()
            r = c.post("/v1/files/upload", headers=key, data={"user": USER},
                       files={"file": ("weyland-smoke.txt", sent, "text/plain")})
            url = check_upload(r.status_code, _json(r))
            r = c.get(url)
            check_readback(r.status_code, r.content, sent)

            step = "cleanup"
            r = c.request("DELETE", f"/v1/conversations/{chat['conversation_id']}", headers=key, json={"user": USER})
            if r.status_code not in (200, 204):
                raise SmokeFail(f"deleting the conversation answered HTTP {r.status_code}")
    except SmokeFail as e:
        print(f"dify-smoke: FAIL {step}: {e}")
        return 1
    except httpx.HTTPError as e:
        print(f"dify-smoke: FAIL {step}: {type(e).__name__}: {e}")
        return 1

    print(f"dify-smoke: OK app={app_id} chat={wall:.1f}s tokens={chat['total_tokens']} file=round-trip "
          f"({len(sent)} bytes) conversation=deleted")
    return 0


if __name__ == "__main__":
    sys.exit(run(sys.argv[1:], sys.stdin.read()))
