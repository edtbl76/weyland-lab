"""plan_check.py: is a plan from an imported, empty-state copy of tofu/port a match for git? (B273 / EMA-380)

Shape observed 2026-12-15 (OpenTofu 1.12.6, port-labs 2.x): after importing all 37 resources, the plan updates 7
scorecards in place whose rules are the same set in another order (Port returns them in its own order), and their
`id` becomes known-after-apply. The owner's decision: that reorder is a match; any other change is not.
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "..", "lib", "port-restore-rehearsal", "plan_check.py")

RULE_A = {"identifier": "a", "level": "Bronze", "title": "A", "query": {"combinator": "and", "conditions": ["x"]}}
RULE_B = {"identifier": "b", "level": "Gold", "title": "B", "query": {"combinator": "and", "conditions": ["y"]}}


def _rc(address, actions, before, after, after_unknown=None):
    rtype = address.split(".")[0]
    return {"address": address, "type": rtype, "change": {
        "actions": actions, "before": before, "after": after, "after_unknown": after_unknown or {}}}


def _sc(rules, rid="service:s"):
    return {"id": rid, "identifier": "s", "blueprint": "service", "title": "S", "rules": rules}


def _noop(address):
    v = {"id": address.split(".")[1], "identifier": address.split(".")[1]}
    return _rc(address, ["no-op"], v, v)


def _run(tmp_path, changes, expected):
    p = tmp_path / "plan.json"
    p.write_text(json.dumps({"resource_changes": changes}))
    return subprocess.run([sys.executable, TOOL, str(p), str(expected)], capture_output=True, text=True)


def test_all_no_op_is_a_match(tmp_path):
    r = _run(tmp_path, [_noop("port_blueprint.service"), _noop("port_action.scale")], 2)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "MATCH resources=2 reordered=0" in r.stdout


def test_scorecard_rules_reordered_only_is_a_match(tmp_path):
    before = _sc([RULE_A, RULE_B])
    after = _sc([RULE_B, RULE_A], rid=None)
    r = _run(tmp_path, [_noop("port_blueprint.service"),
                        _rc("port_scorecard.s", ["update"], before, after, {"id": True})], 2)
    assert r.returncode == 0, r.stdout + r.stderr
    assert "MATCH resources=2 reordered=1" in r.stdout


def test_a_changed_rule_is_drift(tmp_path):
    changed = dict(RULE_B, level="Silver")
    r = _run(tmp_path, [_rc("port_scorecard.s", ["update"], _sc([RULE_A, RULE_B]), _sc([changed, RULE_A], rid=None),
                            {"id": True})], 1)
    assert r.returncode == 1
    assert "DRIFT port_scorecard.s update" in r.stdout


def test_a_changed_scorecard_attribute_is_drift(tmp_path):
    after = dict(_sc([RULE_B, RULE_A], rid=None), title="Renamed")
    r = _run(tmp_path, [_rc("port_scorecard.s", ["update"], _sc([RULE_A, RULE_B]), after, {"id": True})], 1)
    assert r.returncode == 1
    assert "DRIFT port_scorecard.s update" in r.stdout


def test_a_blueprint_update_is_drift(tmp_path):
    r = _run(tmp_path, [_rc("port_blueprint.service", ["update"], {"id": "service", "title": "Service"},
                            {"id": "service", "title": "Svc"})], 1)
    assert r.returncode == 1
    assert "DRIFT port_blueprint.service update" in r.stdout


def test_a_create_is_drift(tmp_path):
    r = _run(tmp_path, [_rc("port_blueprint.new", ["create"], None, {"identifier": "new"})], 1)
    assert r.returncode == 1
    assert "DRIFT port_blueprint.new create" in r.stdout


def test_fewer_resources_than_expected_is_not_a_pass(tmp_path):
    r = _run(tmp_path, [_noop("port_blueprint.service")], 37)
    assert r.returncode == 2
    assert "1 resources in the plan, expected 37" in r.stdout


def test_an_empty_plan_is_not_a_pass(tmp_path):
    r = _run(tmp_path, [], 0)
    assert r.returncode == 2
    assert "no resources" in r.stdout


def test_unreadable_plan_is_not_a_pass(tmp_path):
    p = tmp_path / "plan.json"
    p.write_text("not json")
    r = subprocess.run([sys.executable, TOOL, str(p), "1"], capture_output=True, text=True)
    assert r.returncode == 2
    assert "cannot read" in r.stdout
