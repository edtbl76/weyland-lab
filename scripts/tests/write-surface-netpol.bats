#!/usr/bin/env bats
# B209 (2026-10-14) — the write surfaces' front doors. NetworkPolicies, enforced by k3s's built-in controller (an Istio
# AuthorizationPolicy can't see the unmeshed callers involved: Traefik, port-agent, store-scaler itself).
#   - dagster-webserver (GraphQL launches ANY job): only dagster-user-code, weyland-tool-server and Traefik (the UI).
#   - store-scaler (/scale scales the data stores): only the port-agent namespace.
#   - realm-of-agents (spends paid Haiku; holds a Bifrost key): the operator, dagster-user-code, the a2a-inspector,
#     Traefik (now behind Keycloak forward-auth), Prometheus and the api-drift job.
# A NetworkPolicy fails SILENTLY on a label typo (it selects nothing, so the surface stays open, or it locks a
# legitimate caller out), so each policy's target and same-namespace sources are cross-checked against the real
# Deployments' pod-template labels, and the exact allowed set is pinned: adding a caller is a deliberate change here.

setup() {
  P="$BATS_TEST_DIRNAME/../../nodes/mother/lab/weyland-platform/k8s"
}

# check <namespace> <policy> <target app label> <port> <expected sources...>
# A source is `app=<label>` (same namespace, must match a Deployment in git) or `ns=<namespace>[,<k>=<v>]` (another
# namespace, optionally narrowed to pods with one label; those workloads are Helm-installed, not in this repo).
check() {
  python3 - "$P" "$@" <<'PY'
import sys, yaml, glob
p, ns, name, target, port, *expected = sys.argv[1:]
docs = [d for f in glob.glob(f"{p}/**/*.yaml", recursive=True) for d in yaml.safe_load_all(open(f)) if isinstance(d, dict)]
pol = next((d for d in docs if d.get("kind") == "NetworkPolicy" and d["metadata"]["name"] == name
            and d["metadata"].get("namespace") == ns), None)
assert pol, f"no NetworkPolicy {ns}/{name}"
deps = {d["metadata"]["name"]: d["spec"]["template"]["metadata"]["labels"] for d in docs
        if d.get("kind") == "Deployment" and d["metadata"].get("namespace") == ns}
spec = pol["spec"]
assert spec["podSelector"]["matchLabels"] == {"app": target}, spec["podSelector"]
assert deps.get(target, {}).get("app") == target, f"no {ns} Deployment {target} with pod label app={target}"
assert spec["policyTypes"] == ["Ingress"], f"policyTypes {spec['policyTypes']}"
rule, *extra = spec["ingress"]
# A MESHED target's sidecar is scraped by Prometheus on :15020 (envoy-stats-monitor). A policy that forgets it silences
# the pod's mesh metrics at its next restart (B211, 2026-10-14: the Realm's went dark under B209). Unmeshed: no such rule.
meshed = str(deps[target].get("sidecar.istio.io/inject", "")).lower() == "true"
want = [{"from": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "monitoring"}},
                   "podSelector": {"matchLabels": {"app.kubernetes.io/name": "prometheus"}}}],
         "ports": [{"protocol": "TCP", "port": 15020}, {"protocol": "TCP", "port": 15090}]}]
if meshed:
    assert extra == want, f"{target} is meshed: its policy must admit Prometheus on 15020/15090 as a second rule, got {extra}"
else:
    assert extra == [], f"{target} is not meshed, unexpected extra rules {extra}"
assert rule["ports"] == [{"protocol": "TCP", "port": int(port)}], rule["ports"]
got = []
for f in rule["from"]:
    nsel = (f.get("namespaceSelector") or {}).get("matchLabels")
    psel = (f.get("podSelector") or {}).get("matchLabels") or {}
    assert set(f) <= {"namespaceSelector", "podSelector"} and (nsel or psel), f"unexpected from-entry {f}"
    if nsel is None:
        assert list(psel) == ["app"], f"same-namespace sources select on app= only: {psel}"
        a = psel["app"]
        assert deps.get(a, {}).get("app") == a, f"allowed source {a} has no {ns} Deployment with pod label app={a}"
        got.append(f"app={a}")
    else:
        assert list(nsel) == ["kubernetes.io/metadata.name"], f"namespaces are selected by name only: {nsel}"
        got.append(",".join([f"ns={nsel['kubernetes.io/metadata.name']}"] + [f"{k}={v}" for k, v in psel.items()]))
assert sorted(got) == sorted(expected), f"allowed {sorted(got)}, expected {sorted(expected)}"
print("ok")
PY
}

@test "the Dagster API admits only dagster-user-code, the tool-server and Traefik, on 3000" {
  run check weyland dagster-webserver-front-door-only dagster-webserver 3000 \
    app=dagster-user-code app=weyland-tool-server "ns=kube-system,app.kubernetes.io/name=traefik"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "n8n admits only Traefik and Alertmanager, on 5678 (U14: its webhooks carry no auth and write to Linear)" {
  run check n8n n8n-front-door-only n8n 5678 \
    "ns=kube-system,app.kubernetes.io/name=traefik" "ns=monitoring,app.kubernetes.io/name=alertmanager"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "store-scaler admits only the port-agent namespace, on 8080" {
  run check data-mesh store-scaler-port-agent-only store-scaler 8080 ns=port-agent
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "the Dagster webserver stays meshed in git (the label was a live-only patch until B209)" {
  run python3 -c "
import yaml,sys
d=[x for x in yaml.safe_load_all(open('$P/dagster/webserver.yaml')) if x and x.get('kind')=='Deployment'][0]
assert d['spec']['template']['metadata']['labels'].get('sidecar.istio.io/inject')=='true', 'inject label missing'
print('ok')"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "the checker fails on a policy that admits a caller nobody listed (it is not a rubber stamp)" {
  run check weyland dagster-webserver-front-door-only dagster-webserver 3000 app=dagster-user-code
  [ "$status" -ne 0 ]
  [[ "$output" == *"expected"* ]]
}

@test "the Realm admits only its seven callers, on 8080 (Bifrost's Agent Gateway added by B249)" {
  run check weyland realm-of-agents-front-door-only realm-of-agents 8080 \
    app=weyland-operator app=dagster-user-code app=a2a-inspector app=bifrost \
    "ns=kube-system,app.kubernetes.io/name=traefik" "ns=monitoring,app.kubernetes.io/name=prometheus" \
    "ns=monitoring,app=api-drift"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "the api-drift job's pods carry the label the Realm's policy admits" {
  run python3 -c "
import yaml
d=[x for x in yaml.safe_load_all(open('$P/monitoring/api-drift.yaml')) if x and x.get('kind')=='CronJob'][0]
assert d['spec']['jobTemplate']['spec']['template']['metadata']['labels'].get('app')=='api-drift'
print('ok')"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "Bifrost's pods carry the label the Realm's policy admits (B249)" {
  run python3 -c "
import yaml
d=[x for x in yaml.safe_load_all(open('$P/bifrost/bifrost.yaml')) if x and x.get('kind')=='Deployment' and x['metadata']['name']=='bifrost'][0]
assert d['spec']['template']['metadata']['labels'].get('app')=='bifrost'
print('ok')"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "every forward-auth middleware upgrades http to https before it authenticates (2026-11-24)" {
  # Over plain http, traefik-forward-auth built redirect_uri=http://auth.weyland.lab/_oauth, which Keycloak rejects
  # (only the https callback is registered): "Invalid parameter: redirect_uri" on realm, kiali and every other
  # forward-auth host. Traefik blocks cross-namespace middleware refs, so each namespace keeps its own copy; in EVERY
  # namespace the name ingresses use (traefik-forward-auth) is a Chain: redirect to https FIRST, then the forwardAuth.
  run python3 -c "
import os, yaml
mw = {}
for dp, _, fs in os.walk('$P'):
    for f in fs:
        if f.endswith(('.yaml', '.yml')):
            for d in yaml.safe_load_all(open(os.path.join(dp, f))):
                if isinstance(d, dict) and d.get('kind') == 'Middleware':
                    mw[(d['metadata'].get('namespace'), d['metadata']['name'])] = d['spec']
auth = [k for k, v in mw.items() if 'forwardAuth' in v]
assert len(auth) >= 10, auth
bad = []
for ns, name in auth:
    chain = mw.get((ns, 'traefik-forward-auth'), {}).get('chain', {}).get('middlewares', [])
    names = [m['name'] for m in chain]
    https = mw.get((ns, 'traefik-forward-auth-https'), {}).get('redirectScheme', {}).get('scheme')
    if name != 'traefik-forward-auth-core' or names != ['traefik-forward-auth-https', 'traefik-forward-auth-core'] or https != 'https':
        bad.append(f'{ns}/{name}')
assert not bad, bad
print('ok', len(auth))"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "realm.weyland.lab sits behind Keycloak forward-auth (it was open to the LAN until B209)" {
  run python3 -c "
import yaml
d=[x for x in yaml.safe_load_all(open('$P/realm-of-agents/ingress.yaml')) if x and x.get('kind')=='Ingress'][0]
mw=(d['metadata'].get('annotations') or {}).get('traefik.ingress.kubernetes.io/router.middlewares','')
assert 'weyland-traefik-forward-auth@kubernetescrd' in mw, mw
print('ok')"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "the A2A Inspector admits only Traefik (its forward-auth'd UI), on 8080" {
  run check weyland a2a-inspector-front-door-only a2a-inspector 8080 "ns=kube-system,app.kubernetes.io/name=traefik"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "buildkitd admits only the CI steps that build (build, golden-path-smoke), on 1234 — and both steps exist" {
  run python3 -c "
import yaml
docs=[d for d in yaml.safe_load_all(open('$P/woodpecker/buildkitd.yaml')) if d]
dep=[d for d in docs if d['kind']=='Deployment'][0]
pol=[d for d in docs if d['kind']=='NetworkPolicy'][0]
assert dep['spec']['template']['metadata']['labels'].get('app')=='buildkitd'
s=pol['spec']; assert s['podSelector']['matchLabels']=={'app':'buildkitd'} and s['policyTypes']==['Ingress']
(rule,)=s['ingress']; assert rule['ports']==[{'protocol':'TCP','port':1234}], rule['ports']
(src,)=rule['from']; assert set(src)=={'podSelector'}, src   # same namespace only, no namespaceSelector
(expr,)=src['podSelector']['matchExpressions']
assert expr=={'key':'woodpecker-ci.org/step','operator':'In','values':['build','golden-path-smoke']}, expr
import glob; steps={s['name'] for f in glob.glob('$BATS_TEST_DIRNAME/../../.woodpecker/*.yml') for s in yaml.safe_load(open(f))['steps']}
missing={'build','golden-path-smoke'}-steps
assert not missing, f'pipeline has no step named {missing}: the policy would lock CI out of buildkitd'
print('ok')"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "the checker refuses a MESHED target's policy that forgets the sidecar metrics rule" {
  T="$(mktemp -d)"; cp -r "$P" "$T/k8s"
  python3 -c "
import yaml
f='$T/k8s/realm-of-agents/netpol.yaml'; d=yaml.safe_load(open(f)); d['spec']['ingress']=d['spec']['ingress'][:1]
yaml.safe_dump(d, open(f,'w'))"
  P="$T/k8s" run check weyland realm-of-agents-front-door-only realm-of-agents 8080 \
    app=weyland-operator app=dagster-user-code app=a2a-inspector \
    "ns=kube-system,app.kubernetes.io/name=traefik" "ns=monitoring,app.kubernetes.io/name=prometheus" \
    "ns=monitoring,app=api-drift"
  rm -rf "$T"
  [ "$status" -ne 0 ]
  [[ "$output" == *"must admit Prometheus on 15020/15090"* ]]
}

# Every NetworkPolicy in the repo, not just the ones named above: a policy that selects a MESHED workload must admit
# Prometheus on the sidecar's 15020/15090, or the pod's mesh metrics go dark at its next restart (B211, 2026-10-14). A
# workload is meshed when its pod template says sidecar.istio.io/inject "true", or it is in data-mesh (namespace-wide
# injection) and doesn't opt out. Policies on Helm-installed workloads the repo can't see are listed, not guessed.
@test "every NetworkPolicy on a meshed workload admits Prometheus on the sidecar ports" {
  run python3 - "$P" <<'PY'
import sys, glob, yaml
p = sys.argv[1]
docs = [d for f in glob.glob(f"{p}/**/*.yaml", recursive=True) for d in yaml.safe_load_all(open(f)) if isinstance(d, dict)]
def tmpl(d):
    s = d.get("spec") or {}
    if d.get("kind") in ("Deployment", "StatefulSet"):
        return (s.get("template") or {}).get("metadata") or {}
    if d.get("kind") == "FlinkDeployment":
        return ((s.get("podTemplate") or {}).get("metadata")) or {}
    return None
work = []
for d in docs:
    m = tmpl(d)
    if m is not None:
        labels = dict(m.get("labels") or {})
        inj = str(labels.get("sidecar.istio.io/inject") or (m.get("annotations") or {}).get("sidecar.istio.io/inject") or "")
        if d.get("kind") == "FlinkDeployment":
            labels.setdefault("app", d["metadata"]["name"])
        work.append((d["metadata"].get("namespace"), labels, inj))
SIDECAR = {"from": [{"namespaceSelector": {"matchLabels": {"kubernetes.io/metadata.name": "monitoring"}},
                     "podSelector": {"matchLabels": {"app.kubernetes.io/name": "prometheus"}}}],
           "ports": [{"protocol": "TCP", "port": 15020}, {"protocol": "TCP", "port": 15090}]}
bad, unknown, checked = [], [], 0
for d in docs:
    if d.get("kind") != "NetworkPolicy" or d["metadata"].get("namespace") == "jupyterhub":
        continue
    ns, sel = d["metadata"].get("namespace"), (d["spec"]["podSelector"].get("matchLabels") or {})
    hits = [w for w in work if w[0] == ns and all(w[1].get(k) == v for k, v in sel.items())]
    if not hits:
        unknown.append(d["metadata"]["name"]); continue
    _, _, inj = hits[0]
    meshed = inj.lower() == "true" or (ns == "data-mesh" and inj.lower() != "false")
    has = SIDECAR in (d["spec"].get("ingress") or [])
    checked += 1
    if meshed and not has: bad.append(f"{d['metadata']['name']}: meshed target, no Prometheus sidecar rule")
    if not meshed and has: bad.append(f"{d['metadata']['name']}: unmeshed target, unexpected sidecar rule")
print(f"checked {checked}; not in the repo (Helm): {sorted(unknown)}")
assert not bad, bad
assert checked >= 10, f"only {checked} policies matched a workload: the scan is not seeing the manifests"
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  echo "$output"
}

# B211 phase 2 (2026-10-14): the registry's pull host is read-only and the pod is reachable only through Traefik (both
# hosts) and registry-ui, so a push has to go through registry-push.weyland.lab's basic auth.
@test "registry: the pull host routes only GET/HEAD (HTTP and HTTPS); the push host needs auth over HTTPS; the pod admits Traefik and registry-ui" {
  run python3 -c "
import yaml
docs=[d for d in yaml.safe_load_all(open('$P/registry/registry.yaml')) if d]
k=lambda kind,name:[d for d in docs if d['kind']==kind and d['metadata']['name']==name]
assert not [d for d in docs if d['kind']=='Ingress' and d['metadata']['name']=='registry'], 'the open pull Ingress is back'
eps=set()
for n in ('registry-pull-https','registry-pull-http'):
    (r,)=k('IngressRoute',n); eps|=set(r['spec']['entryPoints'])
    (route,)=r['spec']['routes']
    assert route['match']=='Host(\`registry.weyland.lab\`) && (Method(\`GET\`) || Method(\`HEAD\`))', route['match']
assert eps=={'web','websecure'}, eps
(push,)=k('Ingress','registry-push'); a=push['metadata']['annotations']
assert a['traefik.ingress.kubernetes.io/router.middlewares']=='weyland-registry-push-auth@kubernetescrd'
assert a['traefik.ingress.kubernetes.io/router.entrypoints']=='websecure'
(mw,)=k('Middleware','registry-push-auth'); assert mw['spec']['basicAuth']['secret']=='registry-push-auth'
env={e['name'] for e in k('Deployment','registry')[0]['spec']['template']['spec']['containers'][0]['env']}
assert 'REGISTRY_HTTP_HOST' not in env, 'REGISTRY_HTTP_HOST pins upload URLs to the read-only host'
print('ok')"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run check weyland registry-traefik-and-ui-only registry 5000 app=registry-ui "ns=kube-system,app.kubernetes.io/name=traefik"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

# B211 stores (2026-10-14). These policies select Helm or multi-label workloads and admit callers across namespaces, by
# job-name and by CI step, so `check` above (one rule, `app=` sources) can't read them. `sources` renders every allowed
# source per port, and each test pins the exact set: adding a caller is a deliberate change here, like the rest.
#   source forms: `app=x` (same namespace, by label), `ns=n,k=v` (another namespace), `<key> In a|b` (matchExpressions),
#   `ip=<cidr>` (an ipBlock — e.g. rogueone 192.168.1.230/32 behind a `-lan` NodePort; it rendered as an EMPTY line
#   until 2026-10-17, so an IP source could never be pinned by name)
sources() {
  python3 - "$P/$1" "$2" "$3" <<'PY'
import sys, yaml
f, name, port = sys.argv[1], sys.argv[2], int(sys.argv[3])
(pol,) = [d for d in yaml.safe_load_all(open(f)) if d and d.get("kind") == "NetworkPolicy" and d["metadata"]["name"] == name]
out = set()
for rule in pol["spec"]["ingress"]:
    if {"protocol": "TCP", "port": port} not in rule["ports"]:
        continue
    for src in rule["from"]:
        nsel = ((src.get("namespaceSelector") or {}).get("matchLabels") or {}).get("kubernetes.io/metadata.name")
        ps = src.get("podSelector") or {}
        parts = [f"ns={nsel}"] if nsel else []
        parts += [f"{k}={v}" for k, v in sorted((ps.get("matchLabels") or {}).items())]
        parts += [f"{e['key']} {e['operator']} {'|'.join(e['values'])}" for e in ps.get("matchExpressions") or []]
        if src.get("ipBlock"):
            parts.append(f"ip={src['ipBlock']['cidr']}")
        out.add(",".join(parts))
print("\n".join(sorted(out)))
PY
}

pinned() {   # pinned <file> <policy> <port> <expected sources...>
  local f="$1" n="$2" port="$3"; shift 3
  run sources "$f" "$n" "$port"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local want; want="$(printf '%s\n' "$@" | sort)"
  [ "$output" = "$want" ] || { printf 'got:\n%s\nwant:\n%s\n' "$output" "$want"; return 1; }
}

@test "Redpanda's Kafka port admits only its listed producers and consumers (and CI's DataHub step)" {
  pinned data-mesh/netpol-redpanda.yaml redpanda-front-door-only 9092 \
    app=kafka-connect app=weyland-flink app=redpanda app=redpanda-console \
    app=rag-index-opensearch app=rag-index-qdrant app=rag-index-weaviate \
    app.kubernetes.io/name=datahub-gms app.kubernetes.io/name=acryl-datahub-actions app.kubernetes.io/name=datahub-frontend \
    "job-name In datahub-system-update|datahub-system-update-nonblk" \
    ns=weyland,app=dagster-user-code ns=weyland,app=rag-index-neo4j ns=weyland,app=rag-index-pgvector \
    ns=jupyterhub,component=singleuser-server \
    "ns=woodpecker,woodpecker-ci.org/step In test-integration-datahub"
}

@test "Redpanda's admin API admits only the console and Redpanda itself" {
  pinned data-mesh/netpol-redpanda.yaml redpanda-front-door-only 9644 app=redpanda app=redpanda-console
}

@test "the shared Valkey admits only its eight clients, the JupyterHub servers, rogueone's NodePort (and Prometheus on the sidecar)" {
  # Dify (B161, 2026-12-06): its cache, Celery broker and agent state, db 4/5/6.
  pinned data-mesh/netpol-valkey.yaml valkey-front-door-only 6379 \
    app=feast-server app=superset app=superset-worker \
    ns=weyland,app=dagster-user-code ns=weyland,app=langfuse-web ns=weyland,app=langfuse-worker ns=weyland,app=sourcebot \
    ns=dify,app.kubernetes.io/instance=dify \
    ns=jupyterhub,component=singleuser-server ip=192.168.1.230/32
  pinned data-mesh/netpol-valkey.yaml valkey-front-door-only 15020 ns=monitoring,app.kubernetes.io/name=prometheus
}

# B233 stage 3 (2026-10-23): Trino authenticates, so its front door is two doors. 8443 (HTTPS, the only port that takes a
# password) admits every real caller — each logs in as its own identity — and rogueone's trino-lan NodePort (30843).
# The notebook entry is narrowed to the owner's server by the spawner's username label. 8080 stopped trusting
# X-Trino-User, and only Traefik's forward-auth'd UI path still uses it.
@test "Trino's HTTP port admits only Traefik (the forward-auth'd web UI)" {
  pinned data-mesh/netpol-trino.yaml trino-front-door-only 8080 ns=kube-system,app.kubernetes.io/name=traefik
}

@test "Trino's HTTPS port admits each logged-in caller, the owner's notebook server and rogueone" {
  pinned data-mesh/netpol-trino.yaml trino-front-door-only 8443 \
    app.kubernetes.io/name=acryl-datahub-actions app=superset app=ranger-admin \
    app=cube app.kubernetes.io/name=lightdash ns=weyland,app=trino-mcp ns=weyland,app=datahub-coverage \
    job-name=perf-trino-k6 ns=weyland,app=dagster-user-code ns=weyland,app=dbt-docs \
    ns=monitoring,app.kubernetes.io/name=prometheus \
    ns=jupyterhub,component=singleuser-server,hub.jupyter.org/username=emangini ip=192.168.1.230/32
}

@test "Trino takes passwords and never trusts a claimed user on plain HTTP" {
  # In Trino 468 allow-insecure-over-http=true means "on HTTP, skip authentication" (a no-credential request got 200 on
  # the throwaway): flipping it back reopens the bypass B233 closed, whatever the NetworkPolicy says.
  run python3 - "$P/data-mesh/trino.yaml" <<'PY'
import sys, yaml
(cm,) = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d.get("kind") == "ConfigMap" and d["metadata"]["name"] == "trino-config"]
props = dict(l.split("=", 1) for l in cm["data"]["config.properties"].splitlines() if "=" in l and not l.lstrip().startswith("#"))
assert props.get("http-server.authentication.type") == "PASSWORD", props.get("http-server.authentication.type")
assert props.get("http-server.authentication.allow-insecure-over-http") == "false", "plain HTTP still trusts X-Trino-User"
assert props.get("http-server.https.enabled") == "true"
print("ok")
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "the RAG OpenSearch admits only its writers, the dashboards and rogueone (the opensearch-lan NodePort)" {
  pinned opensearch/netpol.yaml opensearch-front-door-only 9200 \
    app.kubernetes.io/name=opensearch-dashboards ns=weyland,app=dagster-user-code ns=data-mesh,app=rag-index-opensearch \
    ip=192.168.1.230/32
}

@test "GlitchTip's Valkey admits only GlitchTip" {
  pinned glitchtip/netpol-valkey.yaml glitchtip-valkey-glitchtip-only 6379 app=glitchtip-web app=glitchtip-worker
}

@test "DataHub's OpenSearch admits only GMS and the chart's setup jobs" {
  pinned data-mesh/netpol-datahub-opensearch.yaml datahub-opensearch-datahub-only 9200 \
    app.kubernetes.io/name=datahub-gms "job-name In datahub-system-update|datahub-system-update-nonblk"
}

# B211 DoD re-audit (2026-10-21): these eleven front doors were covered only by the generic sidecar-metrics test above,
# which checks the Prometheus rule, never the callers. Each is now pinned to its exact caller set.

@test "APISIX's etcd admits only APISIX and its dashboard, on 2379" {
  pinned apisix-etcd.yaml weyland-apisix-etcd-apisix-only 2379 app=weyland-apisix app=weyland-apisix-dashboard
}

@test "the Feast server admits only Traefik and dagster-user-code, on 6566" {
  pinned data-mesh/netpol-feast-server.yaml feast-server-front-door-only 6566 \
    "ns=kube-system,app.kubernetes.io/name=traefik" "ns=weyland,app=dagster-user-code"
}

@test "the Flink jobmanager admits the operator and Traefik on 8081, its own pods on RPC/blob, Prometheus on 9249" {
  pinned data-mesh/netpol-flink-jobmanager.yaml weyland-flink-jobmanager-front-door-only 8081 \
    app.kubernetes.io/name=flink-kubernetes-operator "ns=kube-system,app.kubernetes.io/name=traefik"
  pinned data-mesh/netpol-flink-jobmanager.yaml weyland-flink-jobmanager-front-door-only 6123 app=weyland-flink
  pinned data-mesh/netpol-flink-jobmanager.yaml weyland-flink-jobmanager-front-door-only 9249 \
    "ns=monitoring,app.kubernetes.io/name=prometheus"
}

@test "Nessie admits only its six catalog clients, on 19120" {
  pinned data-mesh/netpol-nessie.yaml nessie-front-door-only 19120 \
    app=trino "ns=weyland,app=dagster-user-code" app.kubernetes.io/name=acryl-datahub-actions app=weyland-flink \
    "ns=jupyterhub,component=singleuser-server" "ns=kube-system,app.kubernetes.io/name=traefik"
}

@test "the MCP compositors admit only the MCP gateway (and Bifrost, for the fleet one), on 8000" {
  pinned mcp-servers/netpol-compositors.yaml weyland-mcp-compositor-front-door-only 8000 app=weyland-mcp-gateway app=bifrost
  pinned mcp-servers/netpol-compositors.yaml weyland-mcp-compositor-memory-front-door-only 8000 app=weyland-mcp-gateway
}

@test "MLflow admits only its eleven listed callers (and rogueone's mlflow-lan NodePort), on 5000" {
  pinned mlflow/netpol.yaml mlflow-front-door-only 5000 \
    "ns=weyland,app=dagster-user-code" app=weyland-operator app=weyland-agent app=realm-of-agents app=weyland-tool-server \
    app=ray-head app=anthropic-model-watch "ns=data-mesh,app.kubernetes.io/name=acryl-datahub-actions" \
    "ns=jupyterhub,component=singleuser-server" "ns=kube-system,app.kubernetes.io/name=traefik" ip=192.168.1.230/32
}

@test "OpenSearch Dashboards and promptfoo admit only Traefik (their forward-auth'd UIs)" {
  pinned opensearch/netpol.yaml opensearch-dashboards-front-door-only 5601 "ns=kube-system,app.kubernetes.io/name=traefik"
  pinned promptfoo/netpol.yaml promptfoo-front-door-only 3000 "ns=kube-system,app.kubernetes.io/name=traefik"
}

@test "the operator admits only dagster-user-code, Prometheus and the api-drift job, on 8080" {
  pinned weyland-operator/netpol.yaml weyland-operator-front-door-only 8080 \
    "ns=weyland,app=dagster-user-code" "ns=monitoring,app.kubernetes.io/name=prometheus" "ns=monitoring,app=api-drift"
}

@test "the pinning helper is not a rubber stamp: a missing caller fails" {
  run pinned glitchtip/netpol-valkey.yaml glitchtip-valkey-glitchtip-only 6379 app=glitchtip-web
  [ "$status" -ne 0 ]
  [[ "$output" == *"want:"* ]]
}

# CI #363 (2026-10-14) found it: test-integration-datahub runs rpk from an unmeshed Woodpecker step pod, so it never
# appeared in the mesh metrics the caller lists were built from, and the new Redpanda policy refused it. This reads every
# pipeline step's commands and the repo scripts they run; a step that dials a policied store must be admitted by that
# store's policy, by step name. It must find at least one such step, or the scan isn't reading the pipeline.
@test "every CI step that dials a policied store is admitted by that store's policy" {
  run python3 - "$P" "$BATS_TEST_DIRNAME/../.." <<'PY'
import sys, re, yaml, os
p, root = sys.argv[1], sys.argv[2]
STORES = {   # host pattern -> (policy file, policy name)
    r"redpanda\.data-mesh": ("data-mesh/netpol-redpanda.yaml", "redpanda-front-door-only"),
    r"(?<!glitchtip-)valkey\.data-mesh": ("data-mesh/netpol-valkey.yaml", "valkey-front-door-only"),
    r"glitchtip-valkey\.weyland": ("glitchtip/netpol-valkey.yaml", "glitchtip-valkey-glitchtip-only"),
    r"opensearch-cluster-master\.data-mesh": ("data-mesh/netpol-datahub-opensearch.yaml", "datahub-opensearch-datahub-only"),
    r"registry\.weyland\.svc": ("registry/registry.yaml", "registry-traefik-and-ui-only"),
}
def admitted_steps(f, name):
    (pol,) = [d for d in yaml.safe_load_all(open(f"{p}/{f}")) if d and d.get("kind") == "NetworkPolicy" and d["metadata"]["name"] == name]
    steps = set()
    for rule in pol["spec"]["ingress"]:
        for src in rule["from"]:
            if ((src.get("namespaceSelector") or {}).get("matchLabels") or {}).get("kubernetes.io/metadata.name") != "woodpecker":
                continue
            for e in (src.get("podSelector") or {}).get("matchExpressions") or []:
                if e["key"] == "woodpecker-ci.org/step" and e["operator"] == "In":
                    steps |= set(e["values"])
    return steps
sys.path.insert(0, f"{root}/scripts/lib")
import woodpecker_pipeline as wpl            # .woodpecker/*.yml since B200 (2026-11-18)
bad, dialing = [], []
for _, step in wpl.steps(f"{root}/.woodpecker"):
    text = "\n".join(str(c) for c in step.get("commands") or [])
    for script in set(re.findall(r"scripts/[\w./-]+\.(?:sh|py)", text)):
        if os.path.isfile(f"{root}/{script}"):
            text += "\n" + open(f"{root}/{script}").read()
    for pat, (f, name) in STORES.items():
        if re.search(pat, text):
            dialing.append(f"{step['name']}->{name}")
            if step["name"] not in admitted_steps(f, name):
                bad.append(f"CI step {step['name']} dials {pat} but {name} doesn't admit woodpecker-ci.org/step={step['name']}")
print("dialing:", sorted(dialing))
assert dialing, "no CI step dials a policied store: the scan isn't reading .woodpecker/ or its scripts"
assert not bad, bad
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  echo "$output"
}
