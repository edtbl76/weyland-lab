#!/usr/bin/env bash
# grafana-restore-rehearsal.sh [--break] — prove Grafana rebuilt from git alone serves live's dashboards and datasources,
# every datasource healthy (B273 / EMA-380, 2026-12-14; design approved by the owner the same day).
#
# Grafana's state is reproducible (docs/dr.md row "Grafana"): its dashboards and datasources are provisioned from
# ConfigMaps in git by two sidecars, and users come back through Keycloak SSO. What a lost PVC (grafana.db) costs is
# recorded there: annotations, preferences, and the Grafana MCP's token (re-minted by the owner).
# This runs ONE throwaway pod on mother in namespace monitoring: the live monitoring-grafana pod template, every image
# pinned to the digest live runs, its grafana.db volume EMPTY (lib/grafana-restore-rehearsal/pod.py), its labels its
# own so live's Service never routes to it. The sidecars load the ConfigMaps with live's read-only service account.
# A NetworkPolicy admits no ingress and lets it reach only the API server, DNS, the monitoring namespace (Prometheus,
# Loki, Tempo, Pyroscope) and TimescaleDB. lib/grafana-restore-rehearsal/grafana_facts.sh runs inside live's Grafana
# and inside the copy (each with its own admin environment): the copy must have live's dashboards and datasources by
# uid, and every datasource's health check (a real query against its backend) must pass.
# --break gives the TimescaleDB datasource a wrong password: its health check fails, and so must the rehearsal.
#   run:   bash scripts/grafana-restore-rehearsal.sh      (runbook: docs/runbooks/observability.md)
# EXIT: 0 REHEARSAL OK · 1 REHEARSAL FAIL · 2 could not run / no verdict
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LIB="$REPO_ROOT/scripts/lib/grafana-restore-rehearsal"
NS=monitoring
NAME=grafana-restore-rehearsal
API_SERVER=192.168.1.243   # the kubernetes Service's endpoint (EndpointSlice), port 6443
POLLS=30                   # x 10 s: the sidecars load the dashboards after Grafana starts

usage() { echo "usage: $0 [--break]" >&2; exit 2; }
die() { echo "NOT A PASS: $*" >&2; exit 2; }
fail() { echo "REHEARSAL FAIL $*"; exit 1; }

BREAK=()
case "${1:-}" in "") ;; --break) BREAK=(--break) ;; *) usage ;; esac
[ $# -le 1 ] || usage

value() { tr ' ' '\n' <<<"${2#facts: }" | sed -n "s/^$1=//p"; }
facts_of() { kubectl -n "$NS" exec -i "$1" -c grafana -- sh -s < "$LIB/grafana_facts.sh" 2>/dev/null | grep -m1 '^facts: ' || true; }

# ── live ─────────────────────────────────────────────────────────────────────────────────────────────────────────────
live="$(facts_of deploy/monitoring-grafana)"
[[ "$live" == "facts: auth=ok "* ]] || die "could not read live Grafana's facts (got '${live}')"
[ "$(value unhealthy "$live")" = none ] || die "live Grafana has an unhealthy datasource ($(value unhealthy "$live")): nothing to compare a copy with"

WORK="$(mktemp -d)"
remove_pod() {
  kubectl -n "$NS" delete pod "$NAME" --ignore-not-found --wait=false >/dev/null 2>&1 || true
  kubectl -n "$NS" delete networkpolicy "$NAME" --ignore-not-found >/dev/null 2>&1 || true
}
trap 'remove_pod; rm -r "$WORK" 2>/dev/null || true' EXIT

kubectl -n "$NS" get deploy monitoring-grafana -o json > "$WORK/deploy.json"
kubectl -n "$NS" get pod -l app.kubernetes.io/name=grafana,app.kubernetes.io/instance=monitoring -o json \
  | python3 -c 'import json, sys; print(json.dumps(json.load(sys.stdin)["items"][0]))' > "$WORK/live-pod.json"
python3 "$LIB/pod.py" "$WORK/deploy.json" "$WORK/live-pod.json" "${BREAK[@]}" > "$WORK/pod.json" 2>"$WORK/pod.err" \
  || die "could not build the rehearsal pod ($(head -1 "$WORK/pod.err"))"

# ── the pod ──────────────────────────────────────────────────────────────────────────────────────────────────────────
remove_pod
kubectl -n "$NS" wait --for=delete pod/"$NAME" --timeout=120s >/dev/null 2>&1 || true
kubectl -n "$NS" apply -f - >/dev/null <<YAML
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: { name: ${NAME}, namespace: ${NS} }
spec:
  podSelector: { matchLabels: { app: ${NAME} } }
  policyTypes: [Ingress, Egress]
  egress:
    - to: [ { ipBlock: { cidr: ${API_SERVER}/32 } } ]
      ports: [ { protocol: TCP, port: 6443 } ]
    - to: [ { namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: kube-system } }, podSelector: { matchLabels: { k8s-app: kube-dns } } } ]
      ports: [ { protocol: UDP, port: 53 }, { protocol: TCP, port: 53 } ]
    - to: [ { namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: monitoring } } } ]
    - to: [ { namespaceSelector: { matchLabels: { kubernetes.io/metadata.name: data-mesh } }, podSelector: { matchLabels: { app: timescaledb } } } ]
      ports: [ { protocol: TCP, port: 5432 } ]
YAML
kubectl -n "$NS" apply -f - >/dev/null < "$WORK/pod.json"

echo "→ rebuilding Grafana from git in a throwaway pod$([ ${#BREAK[@]} -gt 0 ] && echo ' (--break: a wrong TimescaleDB password)')…"
phase=""
for _ in $(seq 1 60); do
  phase="$(kubectl -n "$NS" get pod "$NAME" -o jsonpath='{.status.phase}' 2>/dev/null || true)"
  case "$phase" in Running|Succeeded|Failed) break ;; esac
  sleep 5
done
[ "$phase" = Running ] || die "the rehearsal pod is not running (phase '${phase:-unknown}')"

copy=""
for _ in $(seq 1 "$POLLS"); do   # until the sidecars have loaded what live has (or time runs out: then it is judged)
  copy="$(facts_of "$NAME")"
  if [ "$(value dashboards "$copy")" = "$(value dashboards "$live")" ] \
     && [ "$(value datasources "$copy")" = "$(value datasources "$live")" ]; then
    break
  fi
  sleep 10
done
echo "live:     ${live#facts: }"
echo "restored: ${copy#facts: }"

# ── verdict ──────────────────────────────────────────────────────────────────────────────────────────────────────────
case "$copy" in
  "facts: auth=ok "*) ;;
  "facts: error="*) fail "api: the rebuilt Grafana did not answer (${copy#facts: error=})" ;;
  *) fail "api: the rebuilt Grafana did not answer (no facts)" ;;
esac
for key in dashboards dashboard_uids datasources datasource_uids; do
  [ "$(value "$key" "$copy")" = "$(value "$key" "$live")" ] \
    || fail "facts: ${key} restored=$(value "$key" "$copy") live=$(value "$key" "$live")"
done
[ "$(value unhealthy "$copy")" = none ] \
  || fail "health: datasource $(value unhealthy "$copy") did not pass its health check"
echo "REHEARSAL OK app=grafana dashboards=$(value dashboards "$copy") datasources=$(value datasources "$copy") healthy=$(value healthy "$copy")"
