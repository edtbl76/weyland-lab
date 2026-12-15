"""Does a plan from an imported, empty-state copy of tofu/port match git? (B273 / EMA-380, docs/dr.md "Port catalog config")

Reads `tofu show -json <planfile>`. A resource matches when its action is no-op, or when it is a scorecard update
whose only difference is the ORDER of its rules: Port returns rules in its own order, which the code does not follow,
and order does not change how a scorecard scores (owner decision 2026-12-15). Top-level attributes tofu marks
known-after-apply (id, updated_at, updated_by) are not compared. Anything else is drift.

Exit 0 MATCH, 1 DRIFT, 2 NOT A PASS (unreadable plan, no resources, or not the expected count).

    python3 plan_check.py <plan.json> <expected resource count>
"""
import json
import sys


def _key(value):
    return json.dumps(value, sort_keys=True)


def _comparable(values, unknown):
    known = {k: v for k, v in (values or {}).items() if unknown.get(k) is not True}
    if isinstance(known.get("rules"), list):
        known["rules"] = sorted(known["rules"], key=_key)
    return known


def _reorder_only(rc):
    change = rc["change"]
    if rc.get("type") != "port_scorecard" or change["actions"] != ["update"]:
        return False
    unknown = change.get("after_unknown") or {}
    return _key(_comparable(change["before"], unknown)) == _key(_comparable(change["after"], unknown))


def check(plan, expected):
    changes = plan.get("resource_changes") or []
    if not changes:
        return 2, ["NOT A PASS: no resources in the plan"]
    if len(changes) != expected:
        return 2, [f"NOT A PASS: {len(changes)} resources in the plan, expected {expected}"]
    drift, reordered = [], 0
    for rc in changes:
        actions = rc["change"]["actions"]
        if actions == ["no-op"]:
            continue
        if _reorder_only(rc):
            reordered += 1
            continue
        drift.append(f"DRIFT {rc['address']} {'+'.join(actions)}")
    if drift:
        return 1, drift
    return 0, [f"MATCH resources={len(changes)} reordered={reordered}"]


def main(argv):
    if len(argv) != 3:
        print("usage: plan_check.py <plan.json> <expected resource count>")
        return 2
    try:
        with open(argv[1], encoding="utf-8") as fh:
            plan = json.load(fh)
        expected = int(argv[2])
    except (OSError, ValueError) as exc:
        print(f"NOT A PASS: cannot read the plan: {exc}")
        return 2
    code, lines = check(plan, expected)
    print("\n".join(lines))
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv))
