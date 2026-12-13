"""Ask an app's OWN API what state it serves, as one line (B273 / EMA-380, 2026-12-12). Standard library only.

    facts.py <app> <base-url> [--wait SECONDS] [--token-env VAR]
The credential is read from stdin (one per line; Uptime Kuma takes several push URLs), or from env VAR where it already lives (live Bifrost is read from
inside weyland-guard, which holds BIFROST_SETUP_TOKEN), never from argv.

scripts/sqlite-restore-rehearsal.sh runs this twice, against live and against the app restored from its backup in a
throwaway pod, and compares the two lines. It prints exactly one of:

    facts: auth=ok <key>=<value> ...     the credential was accepted; the facts follow
    facts: auth=fail:<status>            the app refused the credential (a restored DB that does not know the user)
    facts: start=fail                    the app never answered its health check within --wait
    facts: error=<Class>:<detail>        anything else; never read as a pass

It decides nothing (exit 0 whenever it printed a line; 2 on a bad command line) and never prints the credential.
"""

import argparse
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request

PER_PAGE = 50
MAX_PAGES = 100
TIMEOUT = 10
BEARER = "Bearer "
BIFROST_PROVIDERS = "/api/providers"


class _Api:
    def __init__(self, base: str, token: str, header: str = "Authorization", scheme: str = BEARER):
        self.base = base.rstrip("/")
        self.token = token
        self.header = header
        self.scheme = scheme
        self.last = ""  # the path being fetched, so a failure names its endpoint
        self.lines: list[str] = []  # every credential line (Uptime Kuma: one push URL or token per line)

    def get(self, path: str):
        self.last = path
        req = urllib.request.Request(self.base + path, headers={self.header: f"{self.scheme}{self.token}"})
        with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:  # noqa: S310 - the URL is the rehearsal's own
            body = resp.read()
        return json.loads(body) if body else None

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


APPS = {
    # app: (health path, the call that proves the credential, collector, auth header, header value prefix)
    "woodpecker": ("/healthz", "/api/user", woodpecker, "Authorization", BEARER),
    "bifrost": ("/health", BIFROST_PROVIDERS, bifrost, "X-Bifrost-Setup-Token", ""),
    "uptime-kuma": ("/", None, uptime_kuma, "X-Unused", ""),
    "open-webui": ("/health", "/api/v1/users/all", open_webui, "Authorization", BEARER),  # push tokens are their own credential, per URL
}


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


def _facts(app: str, base: str, lines: list[str], wait: float) -> str:
    health, auth_path, collect, header, scheme = APPS[app]
    if not _healthy(base, health, wait):
        return "facts: start=fail"
    api = _Api(base, lines[0], header, scheme)
    api.lines = lines
    try:
        if auth_path:
            api.get(auth_path)
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403):
            return f"facts: auth=fail:{exc.code}"
        return f"facts: error=HTTPError:{exc.code}"
    try:
        found = collect(api)
    except urllib.error.HTTPError as exc:
        return f"facts: error=HTTPError:{exc.code}"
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
    args = parser.parse_args(argv)
    if args.app not in APPS:
        print(f"facts.py: unknown app {args.app!r} (known: {', '.join(sorted(APPS))})", file=sys.stderr)
        return 2
    if args.token_env:
        lines = [os.environ.get(args.token_env, "").strip()]
    else:
        lines = [ln.strip() for ln in stdin.read().splitlines()]
    lines = [ln for ln in lines if ln]
    if not lines:
        print(f"facts.py: no credential ({'env ' + args.token_env if args.token_env else 'stdin'})", file=sys.stderr)
        return 2
    print(_facts(args.app, args.base_url, lines, args.wait), file=stdout, flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
