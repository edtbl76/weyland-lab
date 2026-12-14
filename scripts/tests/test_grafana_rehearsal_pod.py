"""scripts/lib/grafana-restore-rehearsal/pod.py (B273 / EMA-380, 2026-12-14): the rehearsal Pod is the live Grafana
Deployment's pod template, rebuilt from git only. Its PVC becomes an empty volume, every image is pinned to the digest
the live pod runs, its labels are its own (live's Service must never route to it), and --break gives the TimescaleDB
datasource a wrong password. Shapes from the live monitoring-grafana Deployment (chart grafana-12.4.4, 2026-12-14)."""
import copy
import importlib.util
import json
import os

import pytest

HERE = os.path.dirname(__file__)
spec = importlib.util.spec_from_file_location(
    "grafana_pod", os.path.join(HERE, "..", "lib", "grafana-restore-rehearsal", "pod.py"))
gp = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gp)

DEPLOY = {"spec": {"template": {
    "metadata": {"labels": {"app.kubernetes.io/name": "grafana", "app.kubernetes.io/instance": "monitoring"}},
    "spec": {
        "serviceAccountName": "monitoring-grafana",
        "securityContext": {"runAsUser": 472, "fsGroup": 472},
        "initContainers": [{"name": "init-chown-data", "image": "docker.io/library/busybox:1.38.0"}],
        "containers": [
            {"name": "grafana-sc-dashboard", "image": "quay.io/kiwigrid/k8s-sidecar:2.7.3"},
            {"name": "grafana", "image": "docker.io/grafana/grafana:13.0.1-security-01",
             "env": [{"name": "GF_SECURITY_ADMIN_USER",
                      "valueFrom": {"secretKeyRef": {"name": "grafana-admin", "key": "admin-user"}}},
                     {"name": "TIMESCALEDB_PASSWORD",
                      "valueFrom": {"secretKeyRef": {"name": "grafana-timescaledb", "key": "password"}}}]}],
        "volumes": [{"name": "config", "configMap": {"name": "monitoring-grafana"}},
                    {"name": "storage", "persistentVolumeClaim": {"claimName": "monitoring-grafana"}}]}}}}

LIVE_POD = {"status": {
    "initContainerStatuses": [{"name": "init-chown-data", "imageID": "docker.io/library/busybox@sha256:1111"}],
    "containerStatuses": [
        {"name": "grafana-sc-dashboard", "imageID": "docker-pullable://quay.io/kiwigrid/k8s-sidecar@sha256:2222"},
        {"name": "grafana", "imageID": "docker.io/grafana/grafana@sha256:3333"}]}}


def _pod(broken=False, deploy=None, live=None):
    return gp.build(copy.deepcopy(deploy or DEPLOY), copy.deepcopy(live or LIVE_POD), broken=broken)


def _container(pod, name):
    return next(c for c in pod["spec"]["containers"] + pod["spec"]["initContainers"] if c["name"] == name)


def test_the_pvc_becomes_an_empty_volume_so_only_git_can_fill_it():
    vols = {v["name"]: v for v in _pod()["spec"]["volumes"]}
    assert vols["storage"] == {"name": "storage", "emptyDir": {}}
    assert vols["config"] == {"name": "config", "configMap": {"name": "monitoring-grafana"}}
    assert "persistentVolumeClaim" not in json.dumps(_pod())


def test_its_labels_are_its_own_so_lives_service_never_routes_to_it():
    meta = _pod()["metadata"]
    assert meta["name"] == "grafana-restore-rehearsal" and meta["namespace"] == "monitoring"
    assert meta["labels"] == {"app": "grafana-restore-rehearsal", "sidecar.istio.io/inject": "false"}


def test_every_image_is_the_digest_the_live_pod_runs():
    pod = _pod()
    assert _container(pod, "init-chown-data")["image"] == "docker.io/library/busybox@sha256:1111"
    assert _container(pod, "grafana-sc-dashboard")["image"] == "quay.io/kiwigrid/k8s-sidecar@sha256:2222"
    assert _container(pod, "grafana")["image"] == "docker.io/grafana/grafana@sha256:3333"


def test_a_container_live_runs_without_a_digest_is_refused():
    live = copy.deepcopy(LIVE_POD)
    live["status"]["containerStatuses"][1]["imageID"] = ""
    with pytest.raises(gp.Refused, match="grafana"):
        _pod(live=live)


def test_a_throwaway_pod_on_mother_with_lives_service_account():
    s = _pod()["spec"]
    assert (s["nodeName"], s["restartPolicy"], s["activeDeadlineSeconds"]) == ("mother", "Never", 1800)
    assert s["serviceAccountName"] == "monitoring-grafana"   # the sidecars read ConfigMaps as live does
    assert s["securityContext"]["runAsUser"] == 472


def test_the_timescaledb_password_is_lives_sealed_secret():
    env = {e["name"]: e for e in _container(_pod(), "grafana")["env"]}
    assert env["TIMESCALEDB_PASSWORD"]["valueFrom"]["secretKeyRef"]["name"] == "grafana-timescaledb"


def test_break_gives_the_timescaledb_datasource_a_wrong_password_and_nothing_else():
    env = {e["name"]: e for e in _container(_pod(broken=True), "grafana")["env"]}
    assert env["TIMESCALEDB_PASSWORD"] == {"name": "TIMESCALEDB_PASSWORD", "value": "rehearsal-wrong-password"}
    assert env["GF_SECURITY_ADMIN_USER"]["valueFrom"]["secretKeyRef"]["name"] == "grafana-admin"


def test_a_template_without_the_storage_pvc_is_refused():
    deploy = copy.deepcopy(DEPLOY)
    deploy["spec"]["template"]["spec"]["volumes"] = deploy["spec"]["template"]["spec"]["volumes"][:1]
    with pytest.raises(gp.Refused, match="storage"):
        _pod(deploy=deploy)
