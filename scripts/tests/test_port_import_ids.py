"""import_ids.py: every Port resource in tofu/port/*.tf, with the id `tofu import` needs (B273 / EMA-380).

The ids come from the .tf files alone, never from tofu state: the rehearsal proves the state can be lost. Id shapes
observed in live state on 2026-12-15: blueprint and action = identifier, integration = installation_id,
scorecard = "<blueprint>:<identifier>".
"""
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "..", "lib", "port-restore-rehearsal", "import_ids.py")

TF = '''resource "port_blueprint" "service" {
  identifier = "service"
  title      = "Service"
  relations = {
    "repo" = {
      target = "githubRepository"
    }
  }
}

resource "port_scorecard" "service_delivery_performance" {
  identifier = "delivery_performance"
  title      = "Delivery Performance"
  blueprint  = "service"
  rules = [
    {
      identifier = "nested_rule_not_an_id"
    }
  ]
}

resource "port_integration" "github_weyland" {
  installation_id       = "github-weyland"
  installation_app_type = "github-ocean"
}

resource "port_action" "scale_data_mesh_store" {
  identifier = "scale_data_mesh_store"
}
'''


def _run(tmp_path, files):
    for name, body in files.items():
        (tmp_path / name).write_text(body)
    return subprocess.run([sys.executable, TOOL, str(tmp_path)], capture_output=True, text=True)


def test_every_type_gets_its_import_id(tmp_path):
    r = _run(tmp_path, {"a.tf": TF})
    assert r.returncode == 0, r.stderr
    assert r.stdout.splitlines() == [
        "port_action.scale_data_mesh_store scale_data_mesh_store",
        "port_blueprint.service service",
        "port_integration.github_weyland github-weyland",
        "port_scorecard.service_delivery_performance service:delivery_performance",
    ]


def test_nested_identifier_is_not_the_resource_id(tmp_path):
    r = _run(tmp_path, {"a.tf": TF})
    assert "nested_rule_not_an_id" not in r.stdout


def test_reads_every_tf_file_and_ignores_others(tmp_path):
    r = _run(tmp_path, {"a.tf": TF, "b.tf": 'resource "port_blueprint" "cost" {\n  identifier = "cost"\n}\n',
                        "notes.json": 'resource "port_blueprint" "ghost" {\n  identifier = "ghost"\n}\n'})
    assert r.returncode == 0, r.stderr
    assert "port_blueprint.cost cost" in r.stdout
    assert "ghost" not in r.stdout


def test_a_resource_with_no_id_attribute_fails_closed(tmp_path):
    r = _run(tmp_path, {"a.tf": 'resource "port_blueprint" "nameless" {\n  title = "x"\n}\n'})
    assert r.returncode == 2
    assert "port_blueprint.nameless" in r.stderr


def test_a_scorecard_without_its_blueprint_fails_closed(tmp_path):
    r = _run(tmp_path, {"a.tf": 'resource "port_scorecard" "s" {\n  identifier = "s"\n}\n'})
    assert r.returncode == 2
    assert "port_scorecard.s" in r.stderr


def test_an_unknown_port_type_fails_closed(tmp_path):
    r = _run(tmp_path, {"a.tf": 'resource "port_page" "home" {\n  identifier = "home"\n}\n'})
    assert r.returncode == 2
    assert "port_page" in r.stderr


def test_no_resources_at_all_fails_closed(tmp_path):
    r = _run(tmp_path, {"a.tf": 'terraform {}\n'})
    assert r.returncode == 2
    assert "no Port resources" in r.stderr
