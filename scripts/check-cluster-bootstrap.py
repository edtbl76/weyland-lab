#!/usr/bin/env python3
"""Every live object is rebuilt from git, or docs/cluster-bootstrap.md says how it comes back (B273 / EMA-380).

A rebuild from git brings back what Argo deploys. This audit finds everything else on the live cluster and requires
each object to be one of:
  tracked    listed in an Argo Application's status.resources (not as a hook: see audit())
  owned      a Secret whose owner is another object (a SealedSecret, a controller)
  generated  recreated by something that IS rebuilt: a namespace an app deploys into, a StatefulSet's claim, a
             dynamically provisioned volume, or a `generated` row of the list
  installed  an `installed` row of the list, whose linked runbook names the object (its recreate step)
  orphan     an `orphan` row: left over on purpose, and a rebuild drops it (it needs no step)
Anything else FAILs, and so does an `installed` or `orphan` row that matches nothing live (stale).

Sources, neither of which holds a Secret's value: Prometheus (kube-state-metrics series: names, namespaces, Secret
owners) and Argo's API, with a read-only account's token in $ARGOCD_AUDIT_TOKEN (`applications, get` only).
Exit 0 OK, 1 FAIL, 2 NOT A PASS (a source gave no answer). Runbook: docs/runbooks/argocd.md.

    python3 scripts/check-cluster-bootstrap.py --prometheus http://192.168.1.243:30909 \\
        --argocd http://192.168.1.243:30880 --list docs/cluster-bootstrap.md
"""
from __future__ import annotations

import argparse
import fnmatch
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

TIMEOUT = 30
CLUSTER_SCOPED = {"Namespace", "PersistentVolume"}
# kind: (kube-state-metrics series, the label holding the object's name)
KINDS = {
    "Deployment": ("kube_deployment_created", "deployment"),
    "StatefulSet": ("kube_statefulset_created", "statefulset"),
    "DaemonSet": ("kube_daemonset_created", "daemonset"),
    "CronJob": ("kube_cronjob_info", "cronjob"),
    "Service": ("kube_service_info", "service"),
    "ConfigMap": ("kube_configmap_info", "configmap"),
    "Secret": ("kube_secret_owner", "secret"),
    "Ingress": ("kube_ingress_info", "ingress"),
    "PersistentVolumeClaim": ("kube_persistentvolumeclaim_info", "persistentvolumeclaim"),
    "NetworkPolicy": ("kube_networkpolicy_created", "networkpolicy"),
    "Namespace": ("kube_namespace_created", "namespace"),
    "PersistentVolume": ("kube_persistentvolume_info", "persistentvolume"),
}
REQUIRED = "kube_secret_owner"  # every cluster has Secrets: no series at all means no data, never "nothing to check"
DYNAMIC_PV = re.compile(r"^pvc-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
ROW = re.compile(r"^\|\s*`([^`]+)`\s*\|\s*(generated|installed|orphan)\s*\|(.*)\|\s*$")
LINK = re.compile(r"\]\((runbooks/[^)#\s]+)")


class NoAnswer(Exception):
    """A source gave nothing to judge: never a pass."""


def _get(url: str, headers=None):
    req = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:  # noqa: S310 - the operator's own Prometheus/Argo
        return json.load(resp)


def live_objects(prometheus: str) -> dict:
    """(kind, namespace, name) -> the Secret's owner kind ('' when it has none, or for other kinds)."""
    live = {}
    for kind, (series, label) in KINDS.items():
        found = _get(prometheus.rstrip("/") + "/api/v1/query?" + urllib.parse.urlencode({"query": series}))
        rows = found.get("data", {}).get("result", [])
        if series == REQUIRED and not rows:
            raise NoAnswer(f"Prometheus returned no {series} series")
        for row in rows:
            m = row["metric"]
            ns = "" if kind in CLUSTER_SCOPED else m.get("namespace", "")
            owner = m.get("owner_kind", "")
            live[(kind, ns, m[label])] = "" if owner == "<none>" else owner
    return live


def argo_apps(argocd: str, token: str) -> list:
    try:
        found = _get(argocd.rstrip("/") + "/api/v1/applications", {"Authorization": f"Bearer {token}"})
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403):
            raise NoAnswer(f"Argo refused the audit token ({exc.code})") from None
        raise
    apps = found.get("items") or []
    if not apps:
        raise NoAnswer("Argo listed no applications")
    return apps


def read_list(path: str) -> list:
    """The list's rows: (pattern, class, how it comes back)."""
    with open(path, encoding="utf-8") as fh:
        return [(m.group(1), m.group(2), m.group(3).strip()) for m in map(ROW.match, fh) if m]


def _key(obj) -> str:
    return "/".join(obj)


def _sts_claim(obj, statefulsets) -> bool:
    """A StatefulSet's volumeClaimTemplate makes `<template>-<statefulset>-<ordinal>`."""
    kind, ns, name = obj
    return kind == "PersistentVolumeClaim" and any(
        re.fullmatch(rf".+-{re.escape(sts)}-\d+", name) for sts_ns, sts in statefulsets if sts_ns == ns)


def _step_problem(pattern: str, how: str, docs_dir: str):
    link = LINK.search(how)
    if not link:
        return "an installed object needs a runbook link"
    name = pattern.rsplit("/", 1)[-1].replace("*", "")
    path = os.path.join(docs_dir, link.group(1))
    try:
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
    except OSError:
        return f"{link.group(1)} does not exist"
    return None if name in text else f"{link.group(1)} does not name {name}"


def _generated(obj, destinations, statefulsets) -> bool:
    kind, _, name = obj
    return (kind == "Namespace" and name in destinations) \
        or (kind == "PersistentVolume" and bool(DYNAMIC_PV.match(name))) or _sts_claim(obj, statefulsets)


def _classify(obj, owner: str, seen: dict, rows: list):
    """The object's class and the list row that explains it (None when no row was needed), or (None, None)."""
    if obj in seen["tracked"]:
        return "tracked", None
    if owner:
        return "owned", None
    if _generated(obj, seen["destinations"], seen["statefulsets"]):
        return "generated", None
    row = next((r for r in rows if fnmatch.fnmatchcase(_key(obj), r[0])), None)
    return (row[1], row) if row else (None, None)


def _row_problems(rows: list, used: set, docs_dir: str) -> list:
    problems = [f"stale: {p} matches nothing live" for p, cls, _ in rows if cls != "generated" and p not in used]
    for pattern, cls, how in rows:
        problem = _step_problem(pattern, how, docs_dir) if cls == "installed" else None
        if problem:
            problems.append(f"no step: {pattern}: {problem}")
    return problems


def audit(live: dict, apps: list, rows: list, docs_dir: str):
    seen = {
        # a hook is listed once a sync ran it, even after the chart stops making it (datahub-auth-secrets, 2026-12-14):
        # live cannot prove a rebuild brings it back, so a hook is explained like any hand-made object
        "tracked": {(r["kind"], r.get("namespace") or "", r["name"])
                    for a in apps for r in (a.get("status") or {}).get("resources") or [] if not r.get("hook")},
        "destinations": {(a.get("spec") or {}).get("destination", {}).get("namespace") for a in apps} - {None, ""},
        # a claim inherits its StatefulSet's answer: an unexplained StatefulSet fails on its own row
        "statefulsets": {(ns, n) for k, ns, n in live if k == "StatefulSet"},
    }
    counts = dict.fromkeys(("tracked", "owned", "generated", "installed", "orphan"), 0)
    unexplained, used = [], set()
    for obj in sorted(live):
        cls, row = _classify(obj, live[obj], seen, rows)
        if cls is None:
            unexplained.append(obj)
            continue
        counts[cls] += 1
        if row:
            used.add(row[0])
    return counts, unexplained, _row_problems(rows, used, docs_dir)


def main(argv: list) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--prometheus", required=True)
    ap.add_argument("--argocd", required=True)
    ap.add_argument("--list", required=True, help="docs/cluster-bootstrap.md")
    args = ap.parse_args(argv)
    token = os.environ.get("ARGOCD_AUDIT_TOKEN", "")
    try:
        if not token:
            raise NoAnswer("ARGOCD_AUDIT_TOKEN is empty")
        live, apps = live_objects(args.prometheus), argo_apps(args.argocd, token)
    except NoAnswer as exc:
        print(f"NOT A PASS: {exc}")
        return 2
    except (OSError, ValueError) as exc:  # URLError is an OSError
        print(f"NOT A PASS: a source did not answer ({type(exc).__name__}: {exc})")
        return 2
    rows = read_list(args.list)
    counts, unexplained, problems = audit(live, apps, rows, os.path.dirname(os.path.abspath(args.list)))
    summary = " ".join(f"{k}={v}" for k, v in counts.items())
    if unexplained or problems:
        print(f"cluster-bootstrap: FAIL unexplained={len(unexplained)} problems={len(problems)} objects={len(live)}")
        for obj in unexplained:
            print(f"  {_key(obj)}")
        for problem in problems:
            print(f"  {problem}")
        print("Each live object must be Argo-tracked, owned, generated, or a row of the list with its recreate step.")
        return 1
    print(f"cluster-bootstrap: OK objects={len(live)} {summary}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
