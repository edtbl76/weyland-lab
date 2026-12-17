"""check-cluster-bootstrap.py: every live object is rebuilt from git, or the bootstrap list says how it comes back.

The fakes answer like the real sources did on 2026-12-14: Prometheus `/api/v1/query` (kube-state-metrics series; a
Secret's owner is `owner_kind`, `<none>` when it has none) and Argo `GET /api/v1/applications` (each app's
`status.resources` and `spec.destination`). The audit never sees a Secret's value: neither source has one.
"""
import http.server
import json
import os
import subprocess
import sys
import threading
import urllib.parse

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "check-cluster-bootstrap.py")
TOKEN = "argo-audit-token-not-real"

LIST = """# Cluster bootstrap

| Match | Class | How it comes back |
|---|---|---|
| `ConfigMap/*/kube-root-ca.crt` | generated | Kubernetes writes it into every namespace |
| `Secret/*/sh.helm.release.v1.*` | generated | Helm's record of a release; the install writes it |
| `Deployment/argocd/argocd-*` | installed | [Argo's Helm install](runbooks/argocd.md) |
| `Namespace//argocd` | installed | [Argo's Helm install](runbooks/argocd.md) |
| `Secret/weyland/grafana-mcp-token` | installed | [create it](runbooks/grafana-mcp.md) |
"""
RUNBOOKS = {"argocd.md": "helm upgrade argocd ... argocd-server", "grafana-mcp.md": "kubectl create secret grafana-mcp-token"}


def _series(kind_label, rows):
    return [{"metric": {"namespace": ns, kind_label: n, **extra}, "value": [0, "1"]} for ns, n, extra in rows]


LIVE = {
    "kube_deployment_created": _series("deployment", [("argocd", "argocd-server", {}), ("weyland", "bifrost", {})]),
    "kube_secret_owner": _series("secret", [
        ("weyland", "grafana-mcp-token", {"owner_kind": "<none>"}),
        ("weyland", "bifrost-db", {"owner_kind": "SealedSecret", "owner_name": "bifrost-db"}),
        ("argocd", "sh.helm.release.v1.argocd.v3", {"owner_kind": "<none>"})]),
    "kube_configmap_info": _series("configmap", [("weyland", "kube-root-ca.crt", {}), ("weyland", "bifrost-config", {})]),
    "kube_statefulset_created": _series("statefulset", [("data-mesh", "redpanda", {})]),
    "kube_persistentvolumeclaim_info": _series("persistentvolumeclaim", [("data-mesh", "datadir-redpanda-0", {}),
                                                                         ("data-mesh", "datadir-redpanda-0", {})]),
    "kube_persistentvolume_info": [{"metric": {"persistentvolume": "pvc-0a3b8fa8-2cc8-48d6-ad7b-a7517da9f662"}}],
    "kube_namespace_created": [{"metric": {"namespace": n}} for n in ("weyland", "argocd", "data-mesh")],
}
APPS = [{"metadata": {"name": "bifrost"}, "spec": {"destination": {"namespace": "weyland"}},
         "status": {"resources": [{"kind": "Deployment", "namespace": "weyland", "name": "bifrost"},
                                  {"kind": "ConfigMap", "namespace": "weyland", "name": "bifrost-config"},
                                  {"kind": "SealedSecret", "namespace": "weyland", "name": "bifrost-db"}]}},
        {"metadata": {"name": "redpanda"}, "spec": {"destination": {"namespace": "data-mesh"}},
         "status": {"resources": [{"kind": "StatefulSet", "namespace": "data-mesh", "name": "redpanda"}]}}]


def _serve(live, apps, token=TOKEN):
    class H(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            url = urllib.parse.urlparse(self.path)
            if url.path == "/api/v1/query":
                expr = urllib.parse.parse_qs(url.query)["query"][0]
                body = {"status": "success", "data": {"resultType": "vector", "result": live.get(expr, [])}}
            elif url.path == "/api/v1/applications":
                if self.headers.get("Authorization") != f"Bearer {token}":
                    self.send_response(401)
                    self.end_headers()
                    return
                body = {"items": apps}
            else:
                self.send_response(404)
                self.end_headers()
                return
            data = json.dumps(body).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(data)

    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, f"http://127.0.0.1:{srv.server_address[1]}"


def _run(tmp_path, live=None, apps=None, listing=LIST, runbooks=None, token=TOKEN):
    docs = tmp_path / "docs"
    (docs / "runbooks").mkdir(parents=True)
    (docs / "cluster-bootstrap.md").write_text(listing)
    for name, text in (RUNBOOKS if runbooks is None else runbooks).items():
        (docs / "runbooks" / name).write_text(text)
    srv, url = _serve(LIVE if live is None else live, APPS if apps is None else apps)
    try:
        env = {**os.environ, "ARGOCD_AUDIT_TOKEN": token}
        p = subprocess.run([sys.executable, SCRIPT, "--prometheus", url, "--argocd", url,
                            "--list", str(docs / "cluster-bootstrap.md")], capture_output=True, text=True, env=env,
                           timeout=60)
    finally:
        srv.shutdown()
    return p.returncode, p.stdout + p.stderr


def test_every_object_tracked_owned_generated_or_listed_is_ok(tmp_path):
    code, out = _run(tmp_path)
    assert code == 0, out
    # 2 deployments, 3 secrets, 2 configmaps, 1 sts, 1 pvc (its 2 series are one object), 1 pv, 3 namespaces
    assert "cluster-bootstrap: OK objects=13 tracked=3 owned=1 generated=6 installed=3 orphan=0" in out
    assert TOKEN not in out


def test_a_hand_made_object_nobody_listed_fails_with_its_name(tmp_path):
    live = {**LIVE, "kube_secret_owner": LIVE["kube_secret_owner"] + _series("secret", [
        ("data-mesh", "datahub-secret", {"owner_kind": "<none>"})])}
    code, out = _run(tmp_path, live=live)
    assert code == 1
    assert "cluster-bootstrap: FAIL unexplained=1" in out
    assert "  Secret/data-mesh/datahub-secret" in out


def test_a_listed_install_that_is_no_longer_live_is_stale(tmp_path):
    listing = LIST + "| `Secret/weyland/retired-token` | installed | [create it](runbooks/grafana-mcp.md) |\n"
    code, out = _run(tmp_path, listing=listing, runbooks={**RUNBOOKS, "grafana-mcp.md": RUNBOOKS["grafana-mcp.md"]
                                                          + " retired-token"})
    assert code == 1
    assert "stale: Secret/weyland/retired-token matches nothing live" in out


def test_an_install_whose_runbook_does_not_name_it_has_no_recreate_step(tmp_path):
    code, out = _run(tmp_path, runbooks={**RUNBOOKS, "grafana-mcp.md": "nothing about it"})
    assert code == 1
    assert "no step: Secret/weyland/grafana-mcp-token: runbooks/grafana-mcp.md does not name grafana-mcp-token" in out


def test_an_install_with_no_runbook_link_is_refused(tmp_path):
    listing = LIST.replace("[create it](runbooks/grafana-mcp.md)", "made by hand")
    code, out = _run(tmp_path, listing=listing)
    assert code == 1
    assert "no step: Secret/weyland/grafana-mcp-token: an installed object needs a runbook link" in out


def test_a_namespace_is_explained_by_an_app_that_deploys_into_it(tmp_path):
    apps = [a for a in APPS if a["metadata"]["name"] != "redpanda"]
    code, out = _run(tmp_path, apps=apps)
    assert code == 1
    # with no app deploying into data-mesh, its namespace, StatefulSet and claim are all unexplained
    assert "  Namespace//data-mesh" in out
    assert "  StatefulSet/data-mesh/redpanda" in out


def test_no_data_from_prometheus_is_not_a_pass(tmp_path):
    code, out = _run(tmp_path, live={})
    assert code == 2
    assert "NOT A PASS: Prometheus returned no kube_secret_owner series" in out


def test_argo_refusing_the_token_is_not_a_pass(tmp_path):
    code, out = _run(tmp_path, token="wrong")
    assert code == 2
    assert "NOT A PASS: Argo refused the audit token (401)" in out
    assert "wrong" not in out


def test_no_applications_is_not_a_pass(tmp_path):
    code, out = _run(tmp_path, apps=[])
    assert code == 2
    assert "NOT A PASS: Argo listed no applications" in out


def test_an_orphan_row_explains_an_object_a_rebuild_drops_on_purpose(tmp_path):
    live = {**LIVE, "kube_persistentvolumeclaim_info": LIVE["kube_persistentvolumeclaim_info"] + _series(
        "persistentvolumeclaim", [("data-mesh", "data-prerequisites-kafka-controller-0", {})])}
    listing = LIST + "| `PersistentVolumeClaim/data-mesh/data-prerequisites-kafka-*` | orphan | the retired Kafka's disk |\n"
    code, out = _run(tmp_path, live=live, listing=listing)
    assert code == 0, out
    assert "orphan=1" in out


def test_a_stale_orphan_row_fails_too(tmp_path):
    listing = LIST + "| `PersistentVolumeClaim/data-mesh/gone-*` | orphan | a disk already deleted |\n"
    code, out = _run(tmp_path, listing=listing)
    assert code == 1
    assert "stale: PersistentVolumeClaim/data-mesh/gone-* matches nothing live" in out


def test_a_resource_argo_lists_only_as_a_hook_is_not_tracked(tmp_path):
    # live 2026-12-14: Argo listed datahub-auth-secrets as a hook of app datahub, left from an older chart render; the
    # chart no longer makes it (provisionSecrets: false), so a rebuild would not bring it back
    apps = [{**APPS[0], "status": {"resources": APPS[0]["status"]["resources"] + [
        {"kind": "Secret", "namespace": "weyland", "name": "grafana-mcp-token", "hook": True}]}}, APPS[1]]
    live = {**LIVE, "kube_secret_owner": LIVE["kube_secret_owner"] + _series("secret", [
        ("weyland", "bifrost-auth", {"owner_kind": "<none>"})])}
    apps[0]["status"]["resources"].append({"kind": "Secret", "namespace": "weyland", "name": "bifrost-auth", "hook": True})
    code, out = _run(tmp_path, live=live, apps=apps)
    assert code == 1
    assert "  Secret/weyland/bifrost-auth" in out


def test_the_real_list_explains_the_store_rehearsals_scratch_objects():
    # CI #851/#852 (2026-12-16): a store rehearsal running during CI left this guard two unexplained objects. The
    # rehearsal makes and deletes them itself (scripts/store-rehydrate-rehearsal.sh), so the real list must say so.
    import importlib.util
    spec = importlib.util.spec_from_file_location("ccb", SCRIPT)
    ccb = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(ccb)
    rows = ccb.read_list(os.path.join(HERE, "..", "..", "docs", "cluster-bootstrap.md"))
    seen = {"tracked": set(), "destinations": set(), "statefulsets": set()}
    for kind in ("ConfigMap", "NetworkPolicy"):
        cls, _row = ccb._classify((kind, "weyland", "store-rehydrate-rehearsal"), "", seen, rows)
        assert cls == "generated", kind
