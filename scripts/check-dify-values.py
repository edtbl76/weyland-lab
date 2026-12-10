#!/usr/bin/env python3
"""No Dify pod may get a placeholder credential (B161, 2026-12-05).

The Dify chart (BorisPolonsky/dify-helm) writes every credential into per-component Secrets from
k8s/dify/values.yaml, so every credential value there is a placeholder. Each component overrides the real ones from the
SealedSecret `dify-secrets` with an explicit env entry, which wins over envFrom. A credential a container reads from a
chart Secret as a placeholder, with no such override, would run on that placeholder: for SECRET_KEY, a string anyone can
read in git. Run it on the rendered chart whenever the values or the chart version change (docs/runbooks/dify.md):

    helm template dify <chart> -n weyland -f k8s/dify/values.yaml | python3 scripts/check-dify-values.py

Exit 0: every placeholder credential is overridden. 1: the ones that are not, named. 2: nothing to check.
"""
import base64
import hashlib
import sys

import yaml

SECRETS = "dify-secrets"
# Our values' placeholder, and the chart's own defaults for the credentials we override.
PLACEHOLDERS = ("OVERRIDDEN-BY-dify-secrets", "YOUR-INTERNAL-API-KEY", "difyai123456", "ak-difyai", "sk-difyai")
# Chart defaults kept only as SHA-256: the chart's default global.appSecretKey is shaped like an OpenAI key, and GitHub
# push protection rejects it as a literal (2026-12-05). A decoded value whose hash is listed is a placeholder.
PLACEHOLDER_SHA256 = {"0f44b34c6311bcb547867d393c1c56e6564e03d905fdd023637f549358bf3670"}   # chart 0.40.0 and 0.41.0 appSecretKey


def _is_placeholder(text: str) -> bool:
    return any(p in text for p in PLACEHOLDERS) or hashlib.sha256(text.encode()).hexdigest() in PLACEHOLDER_SHA256


# Containers that inherit a component's Secret but read none of it: the worker's init container only runs
# `until curl http://dify-api:5001/health` (chart 0.40.0 and 0.41.0, worker-deployment.yaml).
READS_NO_CREDENTIALS = {("dify-worker", "check-api")}


def _is_test_hook(doc: dict) -> bool:
    """A Helm `test` hook runs only on `helm test`; Argo CD never syncs it (verified live after the first sync,
    docs/runbooks/dify.md)."""
    return ((doc.get("metadata") or {}).get("annotations") or {}).get("helm.sh/hook") == "test"


def _placeholder_keys(secret: dict) -> set:
    out = set()
    for key, value in (secret.get("data") or {}).items():
        if _is_placeholder(base64.b64decode(value or "").decode(errors="replace")):
            out.add(key)
    for key, text in (secret.get("stringData") or {}).items():
        if _is_placeholder(str(text)):
            out.add(key)
    return out


def _overridden(container: dict) -> set:
    """The env names this container sets explicitly from dify-secrets."""
    return {e["name"] for e in container.get("env") or []
            if ((e.get("valueFrom") or {}).get("secretKeyRef") or {}).get("name") == SECRETS}


def _container_problems(doc: dict, container: dict, secrets: dict) -> list:
    """Each placeholder credential this container reads from a chart Secret without overriding it."""
    if (doc["metadata"]["name"], container["name"]) in READS_NO_CREDENTIALS:
        return []
    kept = _overridden(container)
    out = []
    for ref in container.get("envFrom") or []:
        name = (ref.get("secretRef") or {}).get("name")
        out += [f"{doc['kind']}/{doc['metadata']['name']} container {container['name']}: {key} comes from "
                f"Secret {name} as a placeholder" for key in sorted(secrets.get(name, set()) - kept)]
    return out


def check(docs: list) -> list:
    secrets = {d["metadata"]["name"]: _placeholder_keys(d) for d in docs if d.get("kind") == "Secret"}
    problems = []
    for d in docs:
        if d.get("kind") not in ("Deployment", "StatefulSet", "Job") or _is_test_hook(d):
            continue
        spec = d["spec"]["template"]["spec"]
        for c in (spec.get("initContainers") or []) + spec["containers"]:
            problems += _container_problems(d, c, secrets)
    return problems


def main_on(docs: list) -> int:
    if not any(d.get("kind") == "Deployment" for d in docs):
        print("check-dify-values: no Deployment in the input; nothing was checked", file=sys.stderr)
        raise SystemExit(2)
    problems = check(docs)
    for p in problems:
        print(f"PLACEHOLDER: {p}")
    print("check-dify-values: " + ("OK, every placeholder credential is overridden from dify-secrets" if not problems
                                   else f"{len(problems)} placeholder credential(s) not overridden"))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main_on([d for d in yaml.safe_load_all(sys.stdin) if d]))
