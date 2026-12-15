#!/usr/bin/env python3
"""Compare the Argo Applications a fresh Argo rendered from git with live's (B273 / EMA-380).

    compare.py rebuilt.json live.json      (each: `kubectl -n argocd get applications.argoproj.io -o json`)
    compare.py --progress rebuilt.json    (`apps=N pending=M`: apps not yet compared and without an error condition)

OK when the rebuild holds every live app, none has an error condition other than SyncError (its controller may not
create anything, by design), every app was compared (Synced or OutOfSync), and each app's resources equal live's.
Two things are not compared, because a render-only Argo cannot show them:
  - live resources marked `hook: true` (a hook appears only after a sync runs it);
  - the namespace of a kind live has as cluster-scoped (without its CRD, the rebuild cannot know it is cluster-scoped).
Exit 0 OK, 1 FAIL, 2 NOT A PASS.
"""
from __future__ import annotations

import json
import sys

EXPECTED = {"SyncError"}           # the rehearsal's controller is read-only: every sync is refused
COMPARED = {"Synced", "OutOfSync"}


def _apps(path: str) -> dict:
    with open(path, encoding="utf-8") as fh:
        return {a["metadata"]["name"]: a for a in json.load(fh).get("items") or []}


def _resources(app: dict) -> list:
    return (app.get("status") or {}).get("resources") or []


def _ident(r: dict, cluster_kinds: set) -> tuple:
    kind = (r.get("group") or "", r["kind"])
    return (*kind, "" if kind in cluster_kinds else r.get("namespace") or "", r["name"])


def _show(ident: tuple) -> str:
    _, kind, ns, name = ident
    return f"{kind}/{ns}/{name}"


def _app_problems(name: str, app: dict) -> list:
    status = app.get("status") or {}
    problems = [f"{name}: {c['type']}: {c.get('message', '')[:200]}" for c in status.get("conditions") or []
                if c["type"].endswith("Error") and c["type"] not in EXPECTED]
    sync = (status.get("sync") or {}).get("status")
    if sync not in COMPARED:
        problems.append(f"{name}: not compared (sync status {sync})")
    return problems


def compare(rebuilt: dict, live: dict):
    cluster_kinds = {(r.get("group") or "", r["kind"]) for a in live.values() for r in _resources(a)
                     if not r.get("namespace")}
    problems, resources, hooks = [], 0, 0
    problems += [f"app missing from the rebuild: {n}" for n in sorted(set(live) - set(rebuilt))]
    problems += [f"app only in the rebuild: {n}" for n in sorted(set(rebuilt) - set(live))]
    for name in sorted(rebuilt):
        problems += _app_problems(name, rebuilt[name])
        if name not in live:
            continue
        hooks += sum(1 for r in _resources(live[name]) if r.get("hook"))
        want = {_ident(r, cluster_kinds) for r in _resources(live[name]) if not r.get("hook")}
        got = {_ident(r, cluster_kinds) for r in _resources(rebuilt[name])}
        resources += len(want & got)
        problems += [f"{name}: live only (git does not render it): {_show(i)}" for i in sorted(want - got)]
        problems += [f"{name}: rendered only (live lacks it): {_show(i)}" for i in sorted(got - want)]
    return problems, resources, hooks


def progress(rebuilt: dict) -> str:
    pending = sum(1 for a in rebuilt.values()
                  if ((a.get("status") or {}).get("sync") or {}).get("status") not in COMPARED
                  and not any(c["type"].endswith("Error") for c in (a.get("status") or {}).get("conditions") or []))
    return f"apps={len(rebuilt)} pending={pending}"


def main(argv: list) -> int:
    if len(argv) == 2 and argv[0] == "--progress":
        print(progress(_apps(argv[1])))
        return 0
    if len(argv) != 2:
        print(__doc__)
        return 2
    rebuilt, live = _apps(argv[0]), _apps(argv[1])
    if not live:
        print("NOT A PASS: no live applications to compare with")
        return 2
    problems, resources, hooks = compare(rebuilt, live)
    if problems:
        print(f"compare: FAIL problems={len(problems)} apps={len(rebuilt)} of {len(live)}")
        for p in problems:
            print(f"  {p}")
        return 1
    print(f"compare: OK apps={len(rebuilt)} resources={resources} hooks_skipped={hooks}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
