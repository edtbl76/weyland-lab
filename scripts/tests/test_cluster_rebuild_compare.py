"""compare.py: the apps a fresh Argo rendered from git, against live's (B273 / EMA-380).

Shapes from the first rehearsal (2026-12-14, Argo v3.4.4 in kind): every child app is OutOfSync with a SyncError
(the rehearsal's controller may not create anything), and its status.resources is what git renders. Live lists Helm
hooks too (`hook: true`), which a render-only Argo never runs; cluster-scoped kinds whose CRD kind lacks show a
namespace there.
"""
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
COMPARE = os.path.join(HERE, "..", "lib", "cluster-rebuild-rehearsal", "compare.py")


def _app(name, resources, sync="OutOfSync", conditions=("SyncError",)):
    return {"metadata": {"name": name}, "status": {
        "sync": {"status": sync}, "resources": resources,
        "conditions": [{"type": c, "message": f"{c} in {name}"} for c in conditions]}}


def _r(kind, ns, name, group="", **extra):
    return {"group": group, "kind": kind, "namespace": ns, "name": name, **extra}


LIVE = [
    _app("weyland-root", [_r("Application", "argocd", "bifrost", "argoproj.io")], sync="Synced", conditions=()),
    _app("bifrost", [_r("Deployment", "weyland", "bifrost", "apps"), _r("Service", "weyland", "bifrost"),
                     _r("Job", "weyland", "bifrost-migrate", "batch", hook=True)], sync="Synced", conditions=()),
    _app("gatekeeper-constraints", [_r("K8sNoLatestTag", "", "no-latest-images", "constraints.gatekeeper.sh")],
         sync="Synced", conditions=()),
]
REBUILT = [
    _app("weyland-root", [_r("Application", "argocd", "bifrost", "argoproj.io")], sync="Synced", conditions=()),
    _app("bifrost", [_r("Deployment", "weyland", "bifrost", "apps"), _r("Service", "weyland", "bifrost")]),
    _app("gatekeeper-constraints", [_r("K8sNoLatestTag", "gatekeeper-system", "no-latest-images",
                                       "constraints.gatekeeper.sh")]),
]


def _run(tmp_path, rebuilt, live=LIVE):
    (tmp_path / "rebuilt.json").write_text(json.dumps({"items": rebuilt}))
    (tmp_path / "live.json").write_text(json.dumps({"items": live}))
    p = subprocess.run([sys.executable, COMPARE, str(tmp_path / "rebuilt.json"), str(tmp_path / "live.json")],
                       capture_output=True, text=True, timeout=60)
    return p.returncode, p.stdout + p.stderr


def test_every_app_rendered_from_git_matches_live(tmp_path):
    code, out = _run(tmp_path, REBUILT)
    assert code == 0, out
    # 4 resources: the hook is not compared, and the constraint is matched without its namespace
    assert "compare: OK apps=3 resources=4 hooks_skipped=1" in out


def test_a_live_resource_git_no_longer_renders_fails(tmp_path):
    rebuilt = [REBUILT[0], _app("bifrost", [_r("Deployment", "weyland", "bifrost", "apps")]), REBUILT[2]]
    code, out = _run(tmp_path, rebuilt)
    assert code == 1
    assert "bifrost: live only (git does not render it): Service/weyland/bifrost" in out


def test_a_resource_git_renders_that_live_lacks_fails(tmp_path):
    rebuilt = [REBUILT[0], _app("bifrost", REBUILT[1]["status"]["resources"] + [_r("ConfigMap", "weyland", "extra")]),
               REBUILT[2]]
    code, out = _run(tmp_path, rebuilt)
    assert code == 1
    assert "bifrost: rendered only (live lacks it): ConfigMap/weyland/extra" in out


def test_an_app_the_root_did_not_create_fails(tmp_path):
    code, out = _run(tmp_path, REBUILT[:2])
    assert code == 1
    assert "app missing from the rebuild: gatekeeper-constraints" in out


def test_a_comparison_error_fails_even_with_matching_resources(tmp_path):
    rebuilt = [REBUILT[0], _app("bifrost", REBUILT[1]["status"]["resources"], conditions=("SyncError", "ComparisonError")),
               REBUILT[2]]
    code, out = _run(tmp_path, rebuilt)
    assert code == 1
    assert "bifrost: ComparisonError: ComparisonError in bifrost" in out


def test_an_app_never_compared_fails(tmp_path):
    rebuilt = [REBUILT[0], _app("bifrost", REBUILT[1]["status"]["resources"], sync="Unknown"), REBUILT[2]]
    code, out = _run(tmp_path, rebuilt)
    assert code == 1
    assert "bifrost: not compared (sync status Unknown)" in out


def test_a_root_with_a_wrong_path_renders_nothing_and_fails(tmp_path):
    # the --break run: the root app points at a path that does not exist, so it creates no apps
    root = _app("weyland-root", [], sync="Unknown", conditions=("ComparisonError",))
    code, out = _run(tmp_path, [root])
    assert code == 1
    assert "app missing from the rebuild: bifrost" in out
    assert "weyland-root: ComparisonError" in out


def test_no_live_apps_is_not_a_pass(tmp_path):
    code, out = _run(tmp_path, REBUILT, live=[])
    assert code == 2
    assert "NOT A PASS: no live applications to compare with" in out


def _progress(tmp_path, rebuilt):
    (tmp_path / "rebuilt.json").write_text(json.dumps({"items": rebuilt}))
    p = subprocess.run([sys.executable, COMPARE, "--progress", str(tmp_path / "rebuilt.json")],
                       capture_output=True, text=True, timeout=60)
    return p.returncode, p.stdout.strip()


def test_progress_counts_apps_and_those_not_yet_compared(tmp_path):
    rebuilt = [REBUILT[0], _app("bifrost", [], sync="Unknown", conditions=()), REBUILT[2]]
    assert _progress(tmp_path, rebuilt) == (0, "apps=3 pending=1")


def test_progress_an_app_with_an_error_condition_is_settled_not_pending(tmp_path):
    # the --break root never compares (its path does not exist): waiting would not change that
    root = _app("weyland-root", [], sync="Unknown", conditions=("ComparisonError",))
    assert _progress(tmp_path, [root]) == (0, "apps=1 pending=0")
