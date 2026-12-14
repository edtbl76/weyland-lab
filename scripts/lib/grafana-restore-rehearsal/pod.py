#!/usr/bin/env python3
"""B273 (EMA-380, 2026-12-14): the Grafana rehearsal Pod, built from the live monitoring-grafana Deployment.

  pod.py <deployment.json> <live-pod.json> [--break]   ->   the Pod as JSON on stdout

The live pod template, with only what a rebuild from git would have: the `storage` PVC (grafana.db) becomes an empty
volume, so the dashboards and datasources can only come from the ConfigMaps the sidecars load (live's service account,
read-only). Every image is pinned to the digest the live pod runs. Its labels are its own, so live's Service never
routes to it. --break gives the TimescaleDB datasource a wrong password: its health check must fail.
EXIT: 0 the Pod · 2 refused (the input is not what this was built for)
"""
from __future__ import annotations

import json
import sys

NAME = "grafana-restore-rehearsal"
NAMESPACE = "monitoring"
STORAGE = "storage"  # the chart's grafana.db volume
WRONG_PASSWORD = "rehearsal-wrong-password"


class Refused(Exception):
    pass


def _digests(live_pod: dict) -> dict:
    status = live_pod.get("status") or {}
    found = {}
    for s in (status.get("initContainerStatuses") or []) + (status.get("containerStatuses") or []):
        image = (s.get("imageID") or "").removeprefix("docker-pullable://")
        found[s["name"]] = image if "@sha256:" in image else ""
    return found


def build(deploy: dict, live_pod: dict, broken: bool = False) -> dict:
    spec = deploy["spec"]["template"]["spec"]
    if not any(v["name"] == STORAGE and "persistentVolumeClaim" in v for v in spec.get("volumes") or []):
        raise Refused(f"the template has no `{STORAGE}` PVC to replace")
    spec["volumes"] = [{"name": STORAGE, "emptyDir": {}} if v["name"] == STORAGE else v for v in spec["volumes"]]
    digests = _digests(live_pod)
    for c in (spec.get("initContainers") or []) + spec["containers"]:
        if not digests.get(c["name"]):
            raise Refused(f"the live pod runs {c['name']} without a digest to pin")
        c["image"] = digests[c["name"]]
        if broken and c["name"] == "grafana":
            c["env"] = [{"name": e["name"], "value": WRONG_PASSWORD} if e["name"] == "TIMESCALEDB_PASSWORD" else e
                        for e in c.get("env") or []]
    spec.update({"nodeName": "mother", "restartPolicy": "Never", "activeDeadlineSeconds": 1800})
    return {"apiVersion": "v1", "kind": "Pod",
            "metadata": {"name": NAME, "namespace": NAMESPACE,
                         "labels": {"app": NAME, "sidecar.istio.io/inject": "false"}},
            "spec": spec}


def main(argv: list[str]) -> int:
    if len(argv) not in (2, 3) or (len(argv) == 3 and argv[2] != "--break"):
        print("usage: pod.py <deployment.json> <live-pod.json> [--break]", file=sys.stderr)
        return 2
    try:
        with open(argv[0], encoding="utf-8") as d, open(argv[1], encoding="utf-8") as p:
            pod = build(json.load(d), json.load(p), broken=len(argv) == 3)
    except (Refused, OSError, ValueError, KeyError) as exc:
        print(f"refused: {exc}", file=sys.stderr)
        return 2
    json.dump(pod, sys.stdout)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
