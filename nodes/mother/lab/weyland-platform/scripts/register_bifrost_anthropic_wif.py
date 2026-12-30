#!/usr/bin/env python3
"""Bifrost's Anthropic key on workload identity federation (B217, 2026-12-29) — GitOps-durable source of truth.

Bifrost v2.5.1 exchanges a Keycloak JWT for a short-lived Anthropic token itself when an Anthropic key carries
`anthropic_key_config.workload_identity` and an EMPTY static value (a non-empty value silently turns federation off).
The key lives only in Bifrost's `config.db`, so this script is its recorded definition. Every identifier is an `env.`
reference resolved from the Bifrost pod's env (Secret `bifrost-anthropic-wif`, seal_bifrost_anthropic_wif.sh): the
repo is public. The JWT comes from the writer sidecar (scripts/anthropic_wif_token_writer.py) at TOKEN_PATH.

Run in-cluster, like the other register scripts (mode as the argument):
    kubectl -n weyland exec -i deploy/weyland-guard -c weyland-guard -- env BIFROST_URL=http://bifrost.weyland.svc.cluster.local:8080 python - <mode> < nodes/mother/lab/weyland-platform/scripts/register_bifrost_anthropic_wif.py

Modes:
  add           the key `anthropic-wif` exists as owned (created beside the static `anthropic-env`, or repaired).
  check         read-only: the key is as owned, and every virtual key that uses Anthropic can reach it
                (`allow_all_keys`, or it lists `anthropic-wif`); says whether the static key is still there. Exit 1 on drift.
  purge-static  delete the static `anthropic-env`, only when `check` passes (else nothing changes).
  remove        rollback before the purge: delete `anthropic-wif`, refusing if it is the only Anthropic key.
  ensure-vk <consumer>
                phase 2 (2026-12-30): the consumer's own virtual key exists, scoped to Anthropic ONLY and open to every
                Anthropic key (so it reaches `anthropic-wif`). Consumers: CONSUMER_VKS. Prints ONLY one line,
                `<ENV_VAR>=<value>`, meant to be appended to scripts/.env; never run it without redirecting the output.
                Bifrost generates the value and returns it on read under the setup token.

`check` also reports a consumer key that is missing or scoped wrongly; `purge-static` does not wait on them (it guards
only that every Anthropic caller can reach the federated key).

Runbook: docs/runbooks/mcp-gateway.md § Anthropic workload identity.
"""
import os
import sys

PROVIDER = "anthropic"
KEY_NAME = "anthropic-wif"
STATIC_NAME = "anthropic-env"
TOKEN_PATH = "/var/run/secrets/anthropic-wif/token"
REFS = {
    "federation_rule_id": "env.ANTHROPIC_WIF_RULE_ID",
    "organization_id": "env.ANTHROPIC_WIF_ORG_ID",
    "service_account_id": "env.ANTHROPIC_WIF_SERVICE_ACCOUNT_ID",
    "workspace_id": "env.ANTHROPIC_WIF_WORKSPACE_ID",
}
ID_FIELDS = tuple(REFS)
KEYS_PATH = f"/api/providers/{PROVIDER}/keys"
VKS_PATH = "/api/governance/virtual-keys"
# The callers that reach Anthropic through Bifrost's /anthropic route with their own key (B217 phase 2), each key's
# value kept in scripts/.env under the named variable. realm-llm (LiteLLM) predates this and is not owned here.
CONSUMER_VKS = {"mlflow-gateway": "BIFROST_MLFLOW_VK", "anthropic-model-watch": "BIFROST_MODEL_WATCH_VK"}
CONSUMER_DESCRIPTIONS = {
    "mlflow-gateway": "B217: the MLflow AI Gateway's Anthropic endpoint, through Bifrost /anthropic (federated)",
    "anthropic-model-watch": "B217: anthropic-model-watch lists Anthropic's live models through Bifrost (federated)",
}
BASE_ENV = "BIFROST_URL"   # required, passed by the run command; no default, so a missing URL fails loudly


def owned_key() -> dict:
    return {"name": KEY_NAME, "value": "", "models": ["*"], "weight": 1.0, "enabled": True,
            "anthropic_key_config": {"workload_identity": {
                **REFS, "identity_source": {"type": "file", "path": TOKEN_PATH}}}}


def _ok(resp, what):
    if resp.status_code >= 300:
        raise SystemExit(f"{what} {resp.status_code}: {resp.text[:300]}")
    try:
        return resp.json()
    except ValueError:
        return {}


def _keys(client):
    return _ok(client.get(KEYS_PATH), f"GET {KEYS_PATH}").get("keys") or []


def _named(keys, name):
    return next((k for k in keys if k.get("name") == name), None)


def _ref(field):
    """An env reference as Bifrost reads it back ({"ref": "env.X", "type": "env"}), or a plain string."""
    return field.get("ref") if isinstance(field, dict) else field


def _plain(field):
    return field.get("value") if isinstance(field, dict) else field


def drift(key: dict) -> list:
    out = []
    if key.get("enabled") is False:
        out.append("not enabled")
    if (_plain(key.get("value")) or "").strip():
        out.append("has a static value (Bifrost then ignores workload identity and sends it as x-api-key)")
    wi = (key.get("anthropic_key_config") or {}).get("workload_identity")
    if not wi:
        return out + ["no workload identity config"]
    for field, ref in REFS.items():
        if _ref(wi.get(field)) != ref:
            out.append(f"{field} is {_ref(wi.get(field))!r}, not {ref}")
    src = wi.get("identity_source") or {}
    if src.get("type") != "file" or _plain(src.get("path")) != TOKEN_PATH:
        out.append(f"identity_source is {src.get('type')!r} path {_plain(src.get('path'))!r}, not file {TOKEN_PATH}")
    return out


def _unreachable(client) -> list:
    """Virtual keys that use Anthropic but would not select anthropic-wif (they bind keys one by one without it)."""
    out = []
    for vk in _vks(client):
        for pc in vk.get("provider_configs") or []:
            if pc.get("provider") != PROVIDER or pc.get("allow_all_keys"):
                continue
            if KEY_NAME not in {k.get("name") for k in pc.get("keys") or []}:
                out.append(vk.get("name"))
    return out


def _vks(client):
    return _ok(client.get(VKS_PATH), f"GET {VKS_PATH}").get("virtual_keys") or []


def vk_scope_drift(vk: dict) -> list:
    """Why a consumer key is not 'Anthropic only, every Anthropic key', or [] when it is."""
    out = []
    if vk.get("allow_all_providers"):
        out.append("allows every provider")
    pcs = vk.get("provider_configs") or []
    others = sorted({pc.get("provider") for pc in pcs if pc.get("provider") != PROVIDER})
    if others:
        out.append(f"also allows {', '.join(others)}")
    mine = [pc for pc in pcs if pc.get("provider") == PROVIDER]
    if not mine:
        return out + ["no anthropic provider config"]
    if not mine[0].get("allow_all_keys"):
        out.append("cannot reach the Anthropic keys (allow_all_keys is off)")
    return out


def _consumer_problems(client) -> list:
    vks = {v.get("name"): v for v in _vks(client)}
    out = []
    for name in CONSUMER_VKS:
        if name not in vks:
            out.append(f"no {name} virtual key (run ensure-vk {name})")
        else:
            out += [f"virtual key {name}: {d}" for d in vk_scope_drift(vks[name])]
    return out


def _readable(value) -> bool:
    return bool(value) and "*" not in value and "REDACT" not in value.upper()


def ensure_vk(client, name: str) -> None:
    if name not in CONSUMER_VKS:
        raise SystemExit(f"unknown consumer {name!r}: one of {', '.join(CONSUMER_VKS)}")
    vk = next((v for v in _vks(client) if v.get("name") == name), None)
    if vk is None:
        created = _ok(client.post(VKS_PATH, json={
            "name": name, "description": CONSUMER_DESCRIPTIONS[name],
            "provider_configs": [{"provider": PROVIDER, "allowed_models": ["*"], "weight": 1}]}), f"POST {VKS_PATH}")
        vk = created.get("virtual_key") or created
    if vk_scope_drift(vk):
        # A POST stores allow_all_keys false (observed 2026-12-30); only a PUT of the config with key_ids ["*"] opens it.
        pc = next((p for p in vk.get("provider_configs") or [] if p.get("provider") == PROVIDER), {})
        body = {"provider": PROVIDER, "allowed_models": ["*"], "weight": 1, "key_ids": ["*"]}
        if pc.get("id") is not None:
            body = {"id": pc["id"], **body}
        _ok(client.put(f"{VKS_PATH}/{vk['id']}", json={"provider_configs": [body]}), f"PUT {VKS_PATH}/{vk['id']}")
        vk = next((v for v in _vks(client) if v.get("name") == name), {})
        left = vk_scope_drift(vk)
        if left:
            raise SystemExit(f"read-back {name}: " + "; ".join(left))
    if not _readable(vk.get("value") or ""):
        raise SystemExit(f"the {name} key's value is not readable (got a masked or empty value); nothing printed")
    print(f"{CONSUMER_VKS[name]}={vk['value']}")


def _problems(client, keys) -> list:
    key = _named(keys, KEY_NAME)
    problems = [f"no {KEY_NAME} key"] if key is None else [f"{KEY_NAME}: {d}" for d in drift(key)]
    problems += [f"virtual key {n} binds Anthropic keys one by one without {KEY_NAME}" for n in _unreachable(client)]
    return problems


def add(client) -> str:
    key = _named(_keys(client), KEY_NAME)
    if key is None:
        _ok(client.post(KEYS_PATH, json=owned_key()), f"POST {KEYS_PATH}")
        verb = "added"
    elif drift(key):
        _ok(client.put(f"{KEYS_PATH}/{key['id']}", json=owned_key()), f"PUT {KEYS_PATH}/{key['id']}")
        verb = "updated"
    else:
        return f"unchanged: {KEY_NAME} as owned"
    left = drift(_named(_keys(client), KEY_NAME) or {})
    if left:
        raise SystemExit("read-back: " + "; ".join(left))
    return f"{verb}: {KEY_NAME} (workload identity, ids from env.ANTHROPIC_WIF_*, JWT at {TOKEN_PATH})"


def check(client) -> int:
    keys = _keys(client)
    problems = _problems(client, keys) + _consumer_problems(client)
    if problems:
        print("DRIFT: " + "; ".join(problems))
        return 1
    static = "; static key anthropic-env still present (purge pending)" if _named(keys, STATIC_NAME) else ""
    print(f"OK: {KEY_NAME} as owned, reachable by every virtual key that uses Anthropic; consumer keys "
          f"{', '.join(CONSUMER_VKS)} scoped to Anthropic only{static}")
    return 0


def purge_static(client) -> str:
    keys = _keys(client)
    static = _named(keys, STATIC_NAME)
    if static is None:
        return f"unchanged: no {STATIC_NAME} key"
    problems = _problems(client, keys)
    if problems:
        raise SystemExit("refusing to purge the static key: " + "; ".join(problems))
    _ok(client.delete(f"{KEYS_PATH}/{static['id']}"), f"DELETE {KEYS_PATH}/{static['id']}")
    return f"purged: {STATIC_NAME} deleted; Anthropic now runs on {KEY_NAME} only"


def remove(client) -> str:
    keys = _keys(client)
    key = _named(keys, KEY_NAME)
    if key is None:
        return f"unchanged: no {KEY_NAME} key"
    if not [k for k in keys if k.get("name") != KEY_NAME]:
        raise SystemExit(f"refusing to remove {KEY_NAME}: it would leave no Anthropic key (re-add the static key first)")
    _ok(client.delete(f"{KEYS_PATH}/{key['id']}"), f"DELETE {KEYS_PATH}/{key['id']}")
    return f"removed: {KEY_NAME}; Anthropic back on the static key"


def main(argv=None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    modes = {"add", "check", "purge-static", "remove", "ensure-vk"}
    if not argv or argv[0] not in modes or len(argv) != (2 if argv[0] == "ensure-vk" else 1):
        raise SystemExit(f"usage: python - {{{'|'.join(sorted(modes))}}} [consumer, for ensure-vk] "
                         "< register_bifrost_anthropic_wif.py")
    base = os.getenv(BASE_ENV) or ""
    if not base:
        raise SystemExit(f"{BASE_ENV} is not set (see the run command in this script's docstring)")
    import httpx  # in-cluster dependency, imported late so the tests need none
    token = os.getenv("BIFROST_SETUP_TOKEN")
    client = httpx.Client(base_url=base, timeout=30, headers={"X-Bifrost-Setup-Token": token} if token else {})
    mode = argv[0]
    if mode == "check":
        return check(client)
    if mode == "ensure-vk":
        ensure_vk(client, argv[1])
        return 0
    print({"add": add, "purge-static": purge_static, "remove": remove}[mode](client))
    return 0


if __name__ == "__main__":
    sys.exit(main())
