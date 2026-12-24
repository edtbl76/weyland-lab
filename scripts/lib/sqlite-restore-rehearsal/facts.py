"""Ask an app's OWN API what state it serves, as one line (B273 / EMA-380, 2026-12-12). Standard library only.

    facts.py <app> <base-url> [--wait SECONDS] [--token-env VAR]
The credential is read from stdin, one per line (Uptime Kuma: several push URLs; LiteLLM: the master key, then each
virtual key; Keycloak and Superset: the admin username, then its password; GlitchTip: one DSN per app; Langfuse: a
public key then its secret key, per project; Unleash: the admin token), or from env VAR where it already lives (live
Bifrost is read from inside weyland-guard, which holds BIFROST_SETUP_TOKEN), never from argv. MLflow takes none.

scripts/sqlite-restore-rehearsal.sh (the SQLite apps) and scripts/pg-app-restore-rehearsal.sh (the apps restored from
the core Postgres dump) run this against the app restored in a throwaway pod and, where rogueone can reach live's
API, against live too, and compare the lines. It prints exactly one of:

    facts: auth=ok <key>=<value> ...     the credential was accepted; the facts follow
    facts: auth=fail:<status>            the app refused the credential (a restored DB that does not know the user)
    facts: start=fail                    the app never answered its health check within --wait
    facts: error=<Class>:<detail>        anything else; never read as a pass

It decides nothing (exit 0 whenever it printed a line; 2 on a bad command line) and never prints the credential.
"""

from __future__ import annotations  # it also runs in live Nessie's pod, which has Python 3.9

import argparse
import base64
import hashlib
import hmac
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

PER_PAGE = 50
MAX_PAGES = 100
TIMEOUT = 10
CHAT_TIMEOUT = 170  # a cold Ollama model loads before it answers (the MLflow upgrade drill's figure)
BEARER = "Bearer "
HEALTH = "/health"
JSON = "application/json"
BIFROST_PROVIDERS = "/api/providers"
LITELLM_KEYS = "/key/list?return_full_object=true&size=100"
MLFLOW_CHAT_ENDPOINT = "ollama-qwen25-7b"  # served by rogueone's Ollama through the front-door token in the mlflow DB
KC_TOKEN_PATH = "/realms/master/protocol/openid-connect/token"
KC_FINGERPRINTED = ("grafana", "open-webui")  # their secrets are also sealed in git; the rehearsal compares the two
UNLEASH_SHIP_FLAG = "weyland-ship-enabled"  # the deploy gate scripts/ship-images.sh reads
TOOL_SERVER_QUERY = "How is the core Postgres database backed up and restored?"  # any question the corpus answers
TOOL_SERVER_LIMIT = 5
NESSIE_PAGE = 500
BASIC = "Basic "  # the HTTP Basic auth scheme prefix
S3_REGION = "us-east-1"  # the region MinIO and its replica are configured with


class AuthRefused(Exception):
    """A collector that signs in itself (Keycloak) raises this when the app refuses the credential."""

    def __init__(self, status: int):
        super().__init__(status)
        self.status = status


class _Api:
    def __init__(self, base: str, token: str, header: str = "Authorization", scheme: str = BEARER):
        self.base = base.rstrip("/")
        self.token = token
        self.header = header
        self.scheme = scheme
        self.last = ""  # the path being fetched, so a failure names its endpoint
        self.lines: list[str] = []  # every credential line (Uptime Kuma: one push URL or token per line)
        self.at = ""  # nessie --at: list live main at this commit instead of checking the restored app

    def get(self, path: str, token: str | None = None):
        self.last = path
        tok = self.token if token is None else token
        req = urllib.request.Request(self.base + path, headers={self.header: f"{self.scheme}{tok}"})
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:  # noqa: S310 - the URL is the rehearsal's own
            body = resp.read()
        return json.loads(body) if body else None

    def post(self, path: str, data: bytes, content_type: str, timeout: float = TIMEOUT, headers=None):
        self.last = path
        req = urllib.request.Request(self.base + path, data=data, method="POST",
                                     headers={"Content-Type": content_type, **(headers or {})})
        with urllib.request.urlopen(req, timeout=timeout) as resp:  # noqa: S310 - the URL is the rehearsal's own
            body = resp.read()
        return json.loads(body) if body else None

    def raw(self, path: str, token: str | None = None) -> bytes:
        """The body as bytes (an object's content), never parsed."""
        self.last = path
        tok = self.token if token is None else token
        req = urllib.request.Request(self.base + path, headers={self.header: f"{self.scheme}{tok}"})
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:  # noqa: S310 - the URL is the rehearsal's own
            return resp.read()

    def readable(self, path: str) -> bool:
        """True when the path answers 200 with a body; the body is raw bytes (a file), so it is not parsed."""
        self.last = path
        req = urllib.request.Request(self.base + path, headers={self.header: f"{self.scheme}{self.token}"})
        try:
            with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:  # noqa: S310 - the URL is the rehearsal's own
                return resp.status == 200 and len(resp.read(1)) == 1
        except urllib.error.HTTPError:
            return False

    def paged(self, path: str) -> list:
        """Every item of a paged list. An empty page is JSON null in Woodpecker, so stop on null OR empty."""
        items: list = []
        for page in range(1, MAX_PAGES + 1):
            chunk = self.get(f"{path}?page={page}&perPage={PER_PAGE}")
            if not chunk:
                return items
            items.extend(chunk)
        raise RuntimeError(f"{path}: more than {MAX_PAGES} pages")


def _digest(names) -> str:
    return hashlib.sha256("\n".join(sorted(names)).encode()).hexdigest()[:12]


def _fingerprint(value: str) -> str:
    """12 hex of a secret's SHA-256: enough to tell two values apart, never the value."""
    return hashlib.sha256(value.encode()).hexdigest()[:12]


def woodpecker(api: _Api) -> dict:
    user = api.get("/api/user")
    repos = api.get("/api/user/repos") or []  # NOT paged: the live server ignores page= and returns every repo
    secrets: list[str] = []
    crons = 0
    for repo in repos:
        secrets += [f"{repo['full_name']}/{s['name']}" for s in api.paged(f"/api/repos/{repo['id']}/secrets")]
        crons += len(api.paged(f"/api/repos/{repo['id']}/cron"))
    return {"user": user["login"], "repos": len(repos), "secrets": len(secrets),
            "secret_names": _digest(secrets), "crons": crons}


def _whole(body: dict, key: str, path: str) -> list:
    """A Bifrost list with its totals: refuse a page cut short by `limit` rather than report a smaller count."""
    items = body.get(key) or []
    total = body.get("total_count", body.get("total", len(items)))
    if len(items) != total:
        raise RuntimeError(f"{path}_returned_{len(items)}_of_{total}")
    return items


def bifrost(api: _Api) -> dict:
    providers = _whole(api.get(BIFROST_PROVIDERS), "providers", BIFROST_PROVIDERS)
    vks = _whole(api.get("/api/governance/virtual-keys"), "virtual_keys", "/api/governance/virtual-keys")
    clients = _whole(api.get("/api/mcp/clients"), "clients", "/api/mcp/clients")
    return {"providers": len(providers), "provider_names": _digest(p["name"] for p in providers),
            "virtual_keys": len(vks), "vk_names": _digest(v["name"] for v in vks),
            "mcp_clients": len(clients), "mcp_names": _digest(c["config"]["name"] for c in clients)}


def uptime_kuma(api: _Api) -> dict:
    """Push each token to the RESTORED Kuma. Only the token is taken from a line: the URL in it names live Kuma, and a
    push to live would record a false 'up' heartbeat that hides a job which really missed its push."""
    accepted = 0
    for line in api.lines:
        token = line.split("/api/push/", 1)[-1].split("?", 1)[0]
        try:
            body = api.get(f"/api/push/{token}?status=up&msg=B273-restore-rehearsal&ping=")
        except urllib.error.HTTPError:
            continue  # 404 {"ok": false}: the restored Kuma does not have that monitor (or it is paused)
        if isinstance(body, dict) and body.get("ok") is True:
            accepted += 1
    return {"pushes": len(api.lines), "accepted": accepted}


def open_webui(api: _Api) -> dict:
    users = api.get("/api/v1/users/all")
    chats = api.get("/api/v1/chats/all/db") or []
    models = api.get("/api/v1/models/all") or []
    ollama = api.get("/ollama/config") or {}
    tools = (api.get("/api/v1/configs/tool_servers") or {}).get("TOOL_SERVER_CONNECTIONS") or []
    files = _whole(api.get("/api/v1/files/"), "items", "/api/v1/files/")
    # a file's ROW is in webui.db, its CONTENT in uploads/ (a separate archive): read each one back
    readable = sum(1 for f in files if api.readable(f"/api/v1/files/{f['id']}/content"))
    return {"users": users["total"], "chats": len(chats), "models": len(models),
            "model_ids": _digest(m["id"] for m in models),
            "ollama_urls": _digest(ollama.get("OLLAMA_BASE_URLS") or []), "tool_servers": len(tools),
            "files": len(files), "files_readable": readable}


def litellm(api: _Api) -> dict:
    """lines: the master key (lists every key), then each virtual key. A virtual key the restored database does not
    hold is refused (401) and lowers `accepted`; what each accepted key may call goes into `vk_access`."""
    body = api.get(LITELLM_KEYS)
    keys = _whole(body, "keys", "/key/list")
    accepted, access = 0, []
    for vk in api.lines[1:]:
        try:
            info = (api.get("/key/info", token=vk) or {}).get("info") or {}
        except urllib.error.HTTPError as exc:
            if exc.code in (401, 403):
                continue
            raise
        accepted += 1
        access.append(f"{info.get('key_alias')}:{','.join(sorted(info.get('models') or []))}")
    return {"keys": len(keys), "key_aliases": _digest(str(k.get("key_alias")) for k in keys),
            "vks": len(api.lines) - 1, "accepted": accepted, "vk_access": _digest(access)}


def _mlflow_chat(api: _Api) -> str:
    """A REAL request through the gateway: it decrypts the endpoint's stored secret with the KEK and calls Ollama, the
    call that failed in production on 2026-10-25 while every list passed. Any failure is the fact, never a crash."""
    req = {"model": MLFLOW_CHAT_ENDPOINT, "max_tokens": 5,
           "messages": [{"role": "user", "content": "Reply with the word OK."}]}
    try:
        body = api.post("/gateway/mlflow/v1/chat/completions", json.dumps(req).encode(), JSON,
                        timeout=CHAT_TIMEOUT) or {}
    except urllib.error.HTTPError as exc:
        return f"fail:{exc.code}"
    except OSError as exc:  # timeouts and refused connections
        return f"fail:{type(exc).__name__}"
    text = (((body.get("choices") or [{}])[0].get("message") or {}).get("content") or "").strip()
    return "ok" if text else "fail:empty"


MLFLOW_RUNS = 50  # runs searched per experiment, earliest first, for one that has artifacts


def _mlflow_artifact(api: _Api, run_id: str) -> str:
    """The smallest file at the top of a run's artifacts, or one level into its first directory; "" if none."""
    base = f"/api/2.0/mlflow/artifacts/list?run_id={urllib.parse.quote(run_id)}"
    files = (api.get(base) or {}).get("files") or []
    if files and all(f["is_dir"] for f in files):  # a logged model is a directory
        first = min(f["path"] for f in files)
        files = (api.get(f"{base}&path={urllib.parse.quote(first)}") or {}).get("files") or []
    plain = [f for f in files if not f["is_dir"]]
    return min(plain, key=lambda f: (int(f.get("file_size") or 0), f["path"]))["path"] if plain else ""


def _mlflow_artifacts(api: _Api, experiments: list) -> dict:
    """One artifact per experiment that has any, downloaded through the server (proxied `mlflow-artifacts:` and direct
    `s3://` locations alike), so its bytes come from the artifact store the server is configured with."""
    found, read = [], 0
    for exp in experiments:
        body = json.dumps({"experiment_ids": [exp["experiment_id"]], "max_results": MLFLOW_RUNS,
                           "order_by": ["attributes.start_time ASC"]}).encode()
        for run in (api.post("/api/2.0/mlflow/runs/search", body, JSON) or {}).get("runs") or []:
            run_id = run["info"]["run_id"]
            path = _mlflow_artifact(api, run_id)
            if not path:
                continue
            try:
                got = api.raw(f"/get-artifact?path={urllib.parse.quote(path)}&run_uuid={urllib.parse.quote(run_id)}")
                digest = hashlib.sha256(got).hexdigest()[:12]
                read += 1
            except urllib.error.HTTPError:
                digest = "unreadable"
            found.append(f"{exp['experiment_id']}:{path}:{digest}")
            break
    return {"artifact_experiments": len(found), "artifacts_read": read, "artifact_files": _digest(found)}


def mlflow(api: _Api) -> dict:
    exps = api.post("/api/2.0/mlflow/experiments/search", json.dumps({"max_results": 1000}).encode(),
                    JSON) or {}
    if exps.get("next_page_token"):
        raise RuntimeError("experiments_more_than_one_page")
    models = api.get("/api/2.0/mlflow/registered-models/search?max_results=1000") or {}
    if models.get("next_page_token"):
        raise RuntimeError("registered_models_more_than_one_page")
    endpoints = (api.get("/api/3.0/mlflow/gateway/endpoints/list") or {}).get("endpoints") or []
    secrets = (api.get("/api/3.0/mlflow/gateway/secrets/list") or {}).get("secrets") or []
    return {"experiments": len(exps.get("experiments") or []),
            "registered_models": len(models.get("registered_models") or []),
            "endpoints": len(endpoints), "endpoint_names": _digest(e["name"] for e in endpoints),
            "secrets": len(secrets), "secret_names": _digest(x["secret_name"] for x in secrets),
            "chat": _mlflow_chat(api), **_mlflow_artifacts(api, exps.get("experiments") or [])}


def _keycloak_clients(api: _Api, realm: str, secrets: list, found: dict) -> list:
    """The realm's client ids; each confidential client's secret is added to `secrets` (and fingerprinted into
    `found` for the clients whose secret is also sealed in git)."""
    ids = []
    for c in api.get(f"/admin/realms/{realm}/clients?max=1000"):
        ids.append(f"{realm}/{c['clientId']}")
        if c.get("publicClient") or c.get("bearerOnly") or c.get("clientAuthenticatorType") != "client-secret":
            continue
        value = (api.get(f"/admin/realms/{realm}/clients/{c['id']}/client-secret") or {}).get("value") or ""
        secrets.append(f"{realm}/{c['clientId']}:{value}")
        if realm != "master" and c["clientId"] in KC_FINGERPRINTED:
            found[c["clientId"]] = _fingerprint(value)
    return ids


def keycloak(api: _Api) -> dict:
    """lines: the admin username, then its password. Sign in to the master realm as the admin; a restored database
    without that user's credential refuses it. Client secrets are compared as one digest (and, for the clients whose
    secret is also sealed in git, a fingerprint each); no secret is printed."""
    if len(api.lines) < 2:
        raise RuntimeError("keycloak_needs_a_username_line_and_a_password_line")
    form = urllib.parse.urlencode({"grant_type": "password", "client_id": "admin-cli",
                                   "username": api.lines[0], "password": api.lines[1]}).encode()
    try:
        token = api.post(KC_TOKEN_PATH, form, "application/x-www-form-urlencoded")["access_token"]
    except urllib.error.HTTPError as exc:
        if exc.code in (400, 401, 403):
            raise AuthRefused(exc.code) from None
        raise
    api.token = token
    realms = [r["realm"] for r in api.get("/admin/realms")]
    users, client_ids, secrets, found = 0, [], [], {}
    for realm in realms:
        users += int(api.get(f"/admin/realms/{realm}/users/count"))
        client_ids += _keycloak_clients(api, realm, secrets, found)
    facts = {"realms": len(realms), "realm_names": _digest(realms), "users": users, "clients": len(client_ids),
             "client_ids": _digest(client_ids), "confidential": len(secrets), "client_secrets": _digest(secrets)}
    facts.update({f"secret_{name}": found.get(name, "none") for name in KC_FINGERPRINTED})
    return facts


def unleash(api: _Api) -> dict:
    """The admin token (a raw `Authorization` value) lists projects and every flag; `ship_flag` is the deploy gate
    ship-images.sh reads (weyland-ship-enabled in development: on, off, or absent)."""
    projects = api.get("/api/admin/projects")["projects"]
    flags = _whole(api.get("/api/admin/search/features?limit=1000"), "features", "/api/admin/search/features")
    states, ship = [], "absent"
    for f in flags:
        for env in f.get("environments") or []:
            states.append(f"{f['project']}/{f['name']}/{env['name']}:{env['enabled']}")
            if f["name"] == UNLEASH_SHIP_FLAG and env["name"] == "development":
                ship = "on" if env["enabled"] else "off"
    return {"projects": len(projects), "features": len(flags), "ship_flag": ship, "flag_states": _digest(states)}


def glitchtip(api: _Api) -> dict:
    """lines: each app's DSN. Send one event with each DSN's key to the RESTORED GlitchTip: the host in a DSN names live
    GlitchTip, so only the key and the project id are taken from it. A key the restored database does not hold is
    refused (401/403) and lowers `accepted`."""
    accepted = 0
    for dsn in api.lines:
        parts = urllib.parse.urlsplit(dsn)
        project = parts.path.strip("/").rsplit("/", 1)[-1]
        if not parts.username or not project.isdigit():
            raise RuntimeError("glitchtip_line_is_not_a_dsn")
        event = {"event_id": uuid.uuid4().hex, "message": "B273 restore rehearsal", "level": "info",
                 "platform": "python"}
        query = urllib.parse.urlencode({"sentry_key": parts.username, "sentry_version": "7"})
        try:
            api.post(f"/api/{project}/store/?{query}", json.dumps(event).encode(), JSON)
        except urllib.error.HTTPError as exc:
            if exc.code in (401, 403):
                continue
            raise
        accepted += 1
    return {"dsns": len(api.lines), "accepted": accepted}


def _langfuse_prompts(api: _Api, token: str) -> tuple[int, int]:
    """(prompt names, prompt versions) of one project, across every page."""
    names = versions = 0
    for page in range(1, MAX_PAGES + 1):
        body = api.get(f"/api/public/v2/prompts?limit=100&page={page}", token=token) or {}
        rows = body.get("data") or []
        names += len(rows)
        versions += sum(len(r.get("versions") or []) for r in rows)
        if page >= int((body.get("meta") or {}).get("totalPages") or 0):
            return names, versions
    raise RuntimeError(f"prompts_more_than_{MAX_PAGES}_pages")


def _langfuse_root_observations(api: _Api, token: str) -> int:
    """One project's root observations, from Metrics API v2 (needs LANGFUSE_MIGRATION_V4_ALLOW_PREVIEW_OPT_IN, which
    the rehearsal takes from live's ConfigMap). Its reply is `{"data": [{"count_count": N}]}`, N = 0 when empty
    (live 4.95.0, 2026-12-24); any other shape is an error, never zero."""
    query = {"view": "observations", "metrics": [{"measure": "count", "aggregation": "count"}], "dimensions": [],
             "filters": [{"column": "isRootObservation", "operator": "=", "value": True, "type": "boolean"}],
             "fromTimestamp": "2020-01-01T00:00:00Z",
             "toTimestamp": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + 86400))}
    rows = (api.get("/api/public/v2/metrics?query=" + urllib.parse.quote(json.dumps(query)), token=token) or {})
    count = (rows.get("data") or [{}])[0].get("count_count")
    if count is None:
        raise RuntimeError("langfuse_metrics_v2_returned_no_root_observation_count")
    return int(count)


def langfuse(api: _Api) -> dict:
    """lines: a public key then its secret key, per project. Each pair the restored database holds (its secret is
    checked against the hash salted with SALT) reaches its project's prompts, LLM connections and traces (B272: the
    traces come from ClickHouse, so they prove the restored ClickHouse is the one Langfuse serves). B276: a trace is a
    root observation of the v4 data model, counted by Metrics API v2; it equals
    `countIf(parent_span_id = '') FROM events_full FINAL` per project (checked on live 2026-12-24). v1 /traces reads
    the legacy table, which stops growing once Langfuse writes events only."""
    if len(api.lines) % 2:
        raise RuntimeError("langfuse_needs_public_and_secret_key_lines_in_pairs")
    api.scheme = BASIC
    accepted, projects, names, versions, connections, traces = 0, set(), 0, 0, 0, 0
    for i in range(0, len(api.lines), 2):
        token = base64.b64encode(f"{api.lines[i]}:{api.lines[i + 1]}".encode()).decode()
        try:
            found = (api.get("/api/public/projects", token=token) or {}).get("data") or []
        except urllib.error.HTTPError as exc:
            if exc.code in (401, 403):
                continue
            raise
        accepted += 1
        projects.update(p["id"] for p in found)
        n, v = _langfuse_prompts(api, token)
        names, versions = names + n, versions + v
        meta = (api.get("/api/public/llm-connections?limit=100", token=token) or {}).get("meta") or {}
        connections += int(meta.get("totalItems") or 0)
        traces += _langfuse_root_observations(api, token)
    return {"keypairs": len(api.lines) // 2, "accepted": accepted, "projects": len(projects),
            "prompt_names": names, "prompt_versions": versions, "llm_connections": connections, "traces": traces}


def _superset_count(api: _Api, path: str):
    """A list's count, or `fail:<code>`: with a wrong secret key the dashboard list 500s (--break, 2026-12-13), and an
    abort there would hide whether the connection reads below decrypt."""
    try:
        return int(api.get(path)["count"])
    except urllib.error.HTTPError as exc:
        return f"fail:{exc.code}"


def superset(api: _Api) -> dict:
    """lines: the admin username, then its password (the `db` provider). Every saved database connection is read back:
    each read decrypts the connection's stored password with SUPERSET_SECRET_KEY, so a wrong key lowers
    `databases_readable` instead of aborting."""
    if len(api.lines) < 2:
        raise RuntimeError("superset_needs_a_username_line_and_a_password_line")
    login = json.dumps({"username": api.lines[0], "password": api.lines[1], "provider": "db", "refresh": False})
    try:
        api.token = api.post("/api/v1/security/login", login.encode(), JSON)["access_token"]
    except urllib.error.HTTPError as exc:
        if exc.code in (400, 401, 403):
            raise AuthRefused(exc.code) from None
        raise
    page = "?q=(page_size:100)"
    facts = {name: _superset_count(api, f"/api/v1/{kind}/{page}")
             for name, kind in (("dashboards", "dashboard"), ("charts", "chart"), ("datasets", "dataset"))}
    dbs = api.get(f"/api/v1/database/{page}")
    if len(dbs.get("ids") or []) != int(dbs["count"]):
        raise RuntimeError(f"databases_listed_{len(dbs.get('ids') or [])}_of_{dbs['count']}")
    readable = 0
    for pk in dbs["ids"]:
        try:
            api.get(f"/api/v1/database/{pk}/connection")
        except urllib.error.HTTPError:
            continue
        readable += 1
    facts.update({"databases": int(dbs["count"]), "databases_readable": readable})
    return facts


def lightdash(api: _Api) -> dict:
    """The token (`Authorization: ApiKey <token>`) lists each project's spaces, charts and dashboards. Reading a
    project back decrypts its warehouse connection with LIGHTDASH_SECRET, so a wrong secret lowers
    `warehouses_readable` instead of aborting."""
    projects = api.get("/api/v1/org/projects")["results"]
    readable = spaces = charts = dashboards = 0
    for p in projects:
        base = f"/api/v1/projects/{p['projectUuid']}"
        try:
            if ((api.get(base) or {}).get("results") or {}).get("warehouseConnection", {}).get("type"):
                readable += 1
        except urllib.error.HTTPError:
            pass
        spaces += len(api.get(f"{base}/spaces")["results"])
        charts += len(api.get(f"{base}/charts")["results"])
        dashboards += len(api.get(f"{base}/dashboards")["results"])
    return {"projects": len(projects), "warehouses_readable": readable, "spaces": spaces, "charts": charts,
            "dashboards": dashboards}


def weyland(api: _Api) -> dict:
    """The tool server on the weyland database: one context search over the pgvector backend (the query is embedded by
    the model baked into the image; the content guard fails open, so no call leaves the pod) and the eval history."""
    found = api.post("/context/search?backend=pgvector", json.dumps({"query": TOOL_SERVER_QUERY,
                     "limit": TOOL_SERVER_LIMIT}).encode(), JSON) or {}
    hits = found.get("results") or []
    runs = (api.get("/evals/runs") or {}).get("runs") or []
    board = (api.get("/evals/leaderboard") or {}).get("leaderboard") or []
    return {"search_limit": TOOL_SERVER_LIMIT, "search_hits": len(hits),
            "search_sources": _digest(f"{h.get('source')}#{h.get('chunk_index')}" for h in hits),
            "latest_run": runs[0]["id"] if runs else "none", "leaderboard_models": len(board)}


def _hmac(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode(), hashlib.sha256).digest()


def _s3_present(endpoint: str, access: str, secret: str, location: str) -> bool:
    """HEAD one object (`s3://bucket/key`), path-style and signed with AWS SigV4, standard library only."""
    path = "/" + urllib.parse.quote(location[len("s3://"):], safe="/-_.~")
    host = urllib.parse.urlsplit(endpoint).netloc
    stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    day = stamp[:8]
    payload = hashlib.sha256(b"").hexdigest()
    signed = "host;x-amz-content-sha256;x-amz-date"
    canonical = "\n".join(["HEAD", path, "", f"host:{host}", f"x-amz-content-sha256:{payload}",
                           f"x-amz-date:{stamp}", "", signed, payload])
    scope = f"{day}/{S3_REGION}/s3/aws4_request"
    to_sign = "\n".join(["AWS4-HMAC-SHA256", stamp, scope, hashlib.sha256(canonical.encode()).hexdigest()])
    key = _hmac(_hmac(_hmac(_hmac(f"AWS4{secret}".encode(), day), S3_REGION), "s3"), "aws4_request")
    signature = hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest()
    headers = {"x-amz-date": stamp, "x-amz-content-sha256": payload,
               "Authorization": f"AWS4-HMAC-SHA256 Credential={access}/{scope}, SignedHeaders={signed}, "
                                f"Signature={signature}"}
    req = urllib.request.Request(endpoint.rstrip("/") + path, method="HEAD", headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:  # noqa: S310 - the rehearsal's replica
            return resp.status == 200
    except urllib.error.HTTPError:
        return False


def _nessie_tables(api: _Api, ref: str) -> list:
    """Every Iceberg table entry on `ref`, across pages."""
    tables: list = []
    token = ""
    for _ in range(MAX_PAGES):
        body = api.get(f"/api/v2/trees/{ref}/entries?content=true&max-records={NESSIE_PAGE}{token}") or {}
        tables += [e for e in body.get("entries") or [] if e.get("type") == "ICEBERG_TABLE"]
        if not body.get("hasMore"):
            return tables
        token = "&token=" + urllib.parse.quote(body["token"])
    raise RuntimeError(f"entries_more_than_{MAX_PAGES}_pages")


def _nessie_manifest_list(api: _Api, elements: list) -> str:
    """Load one table through Nessie's own Iceberg REST API (Nessie reads its metadata file from object storage) and
    return its current snapshot's manifest list ("" when there is no snapshot)."""
    ns = urllib.parse.quote("\x1f".join(elements[:-1]), safe="")
    meta = api.get(f"/iceberg/v1/main/namespaces/{ns}/tables/{urllib.parse.quote(elements[-1], safe='')}")["metadata"]
    current = meta.get("current-snapshot-id")
    return next((s["manifest-list"] for s in meta.get("snapshots") or [] if s["snapshot-id"] == current), "")


def nessie(api: _Api) -> dict:
    """Restored (lines: S3 access key, secret key, replica endpoint): main's hash, its tables, each table loaded
    through Nessie's Iceberg REST API, and each manifest list HEADed on the replica. With --at HASH (live, no lines):
    the tables on live main at that commit, or `in_history=no` when live main does not hold it."""
    if api.at:
        try:
            tables = _nessie_tables(api, f"main%40{api.at}")
        except urllib.error.HTTPError as exc:
            if exc.code in (400, 404, 409):
                return {"in_history": "no"}
            raise
        return {"in_history": "yes", "tables": len(tables),
                "table_keys": _digest(".".join(t["name"]["elements"]) for t in tables)}
    if len(api.lines) < 3:
        raise RuntimeError("nessie_needs_s3_key_secret_and_endpoint_lines")
    access, secret, endpoint = api.lines[:3]
    main = next(r for r in api.get("/api/v2/trees")["references"] if r["name"] == "main")
    tables = _nessie_tables(api, "main")
    loaded = present = 0
    for t in tables:
        try:
            manifest = _nessie_manifest_list(api, t["name"]["elements"])
        except urllib.error.HTTPError:
            continue
        loaded += 1
        if manifest and _s3_present(endpoint, access, secret, manifest):
            present += 1
    return {"main_hash": main["hash"], "tables": len(tables),
            "table_keys": _digest(".".join(t["name"]["elements"]) for t in tables),
            "tables_loaded": loaded, "manifests_present": present}


def _lakefs_object_readable(api: _Api, repo: str, branch: str) -> bool:
    """The first object on the branch, read back through lakeFS: its bytes must match lakeFS's own checksum (an MD5,
    or for a multipart upload `<md5>-<parts>`, where only the size can be checked)."""
    found = (api.get(f"/api/v1/repositories/{repo}/refs/{branch}/objects/ls?amount=1") or {}).get("results") or []
    if not found:
        return False
    obj = found[0]
    try:
        body = api.raw(f"/api/v1/repositories/{repo}/refs/{branch}/objects?path={urllib.parse.quote(obj['path'])}")
    except urllib.error.HTTPError:
        return False
    if "-" in obj["checksum"]:
        return len(body) == obj["size_bytes"]
    return hashlib.md5(body, usedforsecurity=False).hexdigest() == obj["checksum"]  # lakeFS's own checksum


def lakefs(api: _Api) -> dict:
    """lines: the access key id, then its secret (Secret lakefs-creds, the key every lakeFS client uses). A restored
    database that does not hold the key, or cannot decrypt it with LAKEFS_AUTH_ENCRYPT_SECRET_KEY, refuses it."""
    if len(api.lines) < 2:
        raise RuntimeError("lakefs_needs_an_access_key_line_and_a_secret_line")
    api.token = base64.b64encode(f"{api.lines[0]}:{api.lines[1]}".encode()).decode()
    try:
        body = api.get("/api/v1/repositories?amount=1000")
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403):
            raise AuthRefused(exc.code) from None
        raise
    if (body.get("pagination") or {}).get("has_more"):
        raise RuntimeError("repositories_more_than_one_page")
    repos = body["results"]
    branches, readable = [], 0
    for r in repos:
        found = api.get(f"/api/v1/repositories/{r['id']}/branches?amount=1000")
        if (found.get("pagination") or {}).get("has_more"):
            raise RuntimeError(f"{r['id']}_branches_more_than_one_page")
        branches += [f"{r['id']}/{b['id']}" for b in found["results"]]
        readable += _lakefs_object_readable(api, r["id"], r["default_branch"])
    return {"repos": len(repos), "repo_names": _digest(f"{r['id']}:{r['storage_namespace']}" for r in repos),
            "branches": len(branches), "branch_names": _digest(branches), "objects_readable": readable}


# the index's entity types, by the GraphQL name its facet reports and the urn prefix the restored rows use
DATAHUB_TYPES = {"DATASET": "dataset", "CHART": "chart", "SCHEMA_FIELD": "schemaField", "GLOSSARY_TERM": "glossaryTerm",
                 "CONTAINER": "container", "TAG": "tag", "DASHBOARD": "dashboard", "APPLICATION": "application",
                 "GLOSSARY_NODE": "glossaryNode", "DATA_JOB": "dataJob", "MLMODEL": "mlModel",
                 "DATA_PRODUCT": "dataProduct", "DOMAIN": "domain", "MLMODEL_GROUP": "mlModelGroup",
                 "CORP_USER": "corpuser", "DATA_FLOW": "dataFlow", "DOCUMENT": "document", "CORP_GROUP": "corpGroup"}
DATAHUB_SAMPLE = 10  # datasets taken from the rebuilt index, each searched for by its own name
DATAHUB_SEARCH = ("query search($input: SearchAcrossEntitiesInput!) { searchAcrossEntities(input: $input) { total "
                  "facets { field aggregations { value count } } searchResults { entity { urn "
                  "... on Dataset { name } } } } }")


def _datahub_search(api: _Api, headers: dict, **inp) -> dict:
    body = json.dumps({"query": DATAHUB_SEARCH, "variables": {"input": {"start": 0, **inp}}}).encode()
    try:
        found = api.post("/api/graphql", body, JSON, headers=headers) or {}
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403):
            raise AuthRefused(exc.code) from None
        raise
    if found.get("errors"):
        raise RuntimeError(f"graphql_{found['errors'][0].get('message', 'error')[:60].replace(' ', '_')}")
    return found["data"]["searchAcrossEntities"]


def datahub(api: _Api) -> dict:
    """lines: the system client's secret (Secret datahub-auth-secrets; GMS takes `Basic __datahub_system:<secret>`).
    The search index rebuilt by RestoreIndices: every entity type's count (checked against the restored rows), and a
    sample of datasets from the index, each of which must be found by searching its own name."""
    headers = {"Authorization": f"Basic __datahub_system:{api.lines[0]}"}
    every = _datahub_search(api, headers, query="*", count=0)
    by_type = {a["value"]: a["count"] for f in every.get("facets") or [] if f["field"] == "_entityType"
               for a in f["aggregations"]}
    out = {f"n_{prefix}": by_type.get(kind, 0) for kind, prefix in DATAHUB_TYPES.items()}
    sample = _datahub_search(api, headers, query="*", count=DATAHUB_SAMPLE, types=["DATASET"])
    hits = [r["entity"] for r in sample.get("searchResults") or [] if r["entity"].get("name")]
    found = 0
    for hit in hits:
        named = _datahub_search(api, headers, query=hit["name"], count=20, types=["DATASET"])
        found += any(r["entity"]["urn"] == hit["urn"] for r in named.get("searchResults") or [])
    return {**out, "searched": len(hits), "found": found}


APPS = {
    # app: (health path, the call that proves the credential, collector, auth header, header value prefix)
    "woodpecker": ("/healthz", "/api/user", woodpecker, "Authorization", BEARER),
    "bifrost": (HEALTH, BIFROST_PROVIDERS, bifrost, "X-Bifrost-Setup-Token", ""),
    "uptime-kuma": ("/", None, uptime_kuma, "X-Unused", ""),
    "open-webui": (HEALTH, "/api/v1/users/all", open_webui, "Authorization", BEARER),  # push tokens are their own credential, per URL
    "litellm": ("/health/liveliness", LITELLM_KEYS, litellm, "Authorization", BEARER),
    "mlflow": (HEALTH, None, mlflow, "X-Unused", ""),
    "keycloak": ("/realms/master", None, keycloak, "Authorization", BEARER),  # signs in itself (a password grant)
    "unleash": (HEALTH, "/api/admin/projects", unleash, "Authorization", ""),  # the raw token, no scheme
    "glitchtip": ("/", None, glitchtip, "X-Unused", ""),  # each DSN carries its own key
    "langfuse": ("/api/public/health", None, langfuse, "Authorization", BASIC),  # one key pair per project
    "superset": (HEALTH, None, superset, "Authorization", BEARER),  # signs in itself (the db provider)
    "lightdash": ("/api/v1/health", "/api/v1/org/projects", lightdash, "Authorization", "ApiKey "),
    "weyland": ("/ready", None, weyland, "X-Unused", ""),  # /ready: the embedding model and the pgvector index
    "nessie": ("/api/v2/config", None, nessie, "X-Unused", ""),  # no auth; S3 lines only for the restored side
    "lakefs": ("/_health", None, lakefs, "Authorization", BASIC),  # signs in itself (Basic key:secret)
    "datahub": ("/health", None, datahub, "X-Unused", ""),  # GMS; the system client signs each request itself
}
OPTIONAL_CREDENTIAL = {"nessie"}  # its --at (live) check takes none
NO_CREDENTIAL = {"mlflow", "weyland"}  # no auth on either (their NodePorts admit rogueone only)


def _healthy(base: str, path: str, wait: float) -> bool:
    deadline = time.monotonic() + wait
    while True:
        try:
            with urllib.request.urlopen(base.rstrip("/") + path, timeout=TIMEOUT) as resp:  # noqa: S310
                if resp.status < 400:
                    return True
        except OSError:  # URLError is an OSError: not up yet
            pass
        if time.monotonic() >= deadline:
            return False
        time.sleep(1)


def _facts(app: str, base: str, lines: list[str], wait: float, at: str = "") -> str:
    health, auth_path, collect, header, scheme = APPS[app]
    if not _healthy(base, health, wait):
        return "facts: start=fail"
    api = _Api(base, lines[0], header, scheme)
    api.lines = lines
    api.at = at
    try:
        if auth_path:
            api.get(auth_path)
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403):
            return f"facts: auth=fail:{exc.code}"
        return f"facts: error=HTTPError:{exc.code}"
    try:
        found = collect(api)
    except AuthRefused as exc:
        return f"facts: auth=fail:{exc.status}"
    except urllib.error.HTTPError as exc:  # name the endpoint: a FAIL must be told from an unrelated one
        return f"facts: error=HTTPError:{exc.code}:{api.last.replace(' ', '_')}"
    except Exception as exc:  # broad on purpose: any failure is reported by class, never read as facts
        detail = f"{api.last}:{str(exc)[:80]}".replace(" ", "_")
        return f"facts: error={type(exc).__name__}:{detail}"
    return "facts: auth=ok " + " ".join(f"{k}={v}" for k, v in found.items())


def main(argv=None, stdin=sys.stdin, stdout=sys.stdout) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("app")
    parser.add_argument("base_url")
    parser.add_argument("--wait", type=float, default=180)
    parser.add_argument("--token-env", default="")
    parser.add_argument("--at", default="", help="nessie: list live main at this commit hash")
    args = parser.parse_args(argv)
    if args.app not in APPS:
        print(f"facts.py: unknown app {args.app!r} (known: {', '.join(sorted(APPS))})", file=sys.stderr)
        return 2
    if args.app in NO_CREDENTIAL:
        lines = ["none"]
    elif args.token_env:
        lines = [os.environ.get(args.token_env, "").strip()]
    else:
        lines = [ln.strip() for ln in stdin.read().splitlines()]
    lines = [ln for ln in lines if ln]
    if not lines and args.app in OPTIONAL_CREDENTIAL:
        lines = ["none"]
    if not lines:
        print(f"facts.py: no credential ({'env ' + args.token_env if args.token_env else 'stdin'})", file=sys.stderr)
        return 2
    print(_facts(args.app, args.base_url, lines, args.wait, args.at), file=stdout, flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
