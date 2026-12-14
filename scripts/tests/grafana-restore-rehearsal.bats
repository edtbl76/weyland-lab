#!/usr/bin/env bats
# scripts/grafana-restore-rehearsal.sh (B273 / EMA-380, 2026-12-14): Grafana rebuilt from git only, in a throwaway
# pod, must serve live's dashboards and datasources, every datasource healthy. These pin its PLUMBING and VERDICT with
# stubs: kubectl (live and copy facts, the pod's phase) and python3 (pod.py; its rules are in
# scripts/tests/test_grafana_rehearsal_pod.py). The real runs are recorded in docs/dr.md.

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../grafana-restore-rehearsal.sh"
  cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
case "$*" in
  *"exec -i deploy/monitoring-grafana"*) cat >/dev/null; printf '%s\n' "${STUB_LIVE-$OK_FACTS}";;
  *"exec -i grafana-restore-rehearsal"*) cat >/dev/null; n=$(cat "$STUB_DIR/polls" 2>/dev/null || echo 0); echo $((n + 1)) > "$STUB_DIR/polls"
      if [ -n "${STUB_FIRST:-}" ] && [ "$n" = 0 ]; then printf '%s\n' "$STUB_FIRST"; else printf '%s\n' "${STUB_COPY-$OK_FACTS}"; fi;;
  *"get deploy monitoring-grafana"*) printf '{"kind":"Deployment"}';;
  *"get pod -l"*) printf '{"items":[{"kind":"Pod","status":{}}]}';;
  *"status.phase"*) printf '%s' "${STUB_PHASE:-Running}";;
  *"apply -f -"*) cat >> "$STUB_DIR/applied";;
  *) cat >/dev/null 2>&1 </dev/null;;
esac
exit 0
SH
  cat > "$T/bin/python3" <<'SH'
#!/bin/sh
case "$*" in
  *pod.py*) echo "$*" > "$STUB_DIR/pod-args"; [ -n "${STUB_REFUSE:-}" ] && { echo 'refused: no storage PVC' >&2; exit 2; }
            printf '{"apiVersion":"v1","kind":"Pod","metadata":{"name":"grafana-restore-rehearsal"}}';;
  *) cat;;   # the one-item extraction from `get pod -l`: the stub's item is enough
esac
SH
  chmod +x "$T/bin/kubectl" "$T/bin/python3"
  printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"; chmod +x "$T/bin/sleep"
  export PATH="$T/bin:$PATH" STUB_DIR="$T"
  export OK_FACTS='facts: auth=ok dashboards=50 dashboard_uids=d50 datasources=5 datasource_uids=s5 healthy=5 unhealthy=none'
}

@test "a copy with live's dashboards and datasources, every one healthy, is REHEARSAL OK" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=grafana dashboards=50 datasources=5 healthy=5"* ]]
  [[ "$(cat "$T/pod-args")" != *--break* ]]
}

@test "the pod may reach only the API server, DNS, the monitoring namespace and TimescaleDB" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'policyTypes: \[Ingress, Egress\]' "$T/applied"
  grep -q 'cidr: 192.168.1.243/32' "$T/applied"
  grep -q 'port: 6443' "$T/applied"
  grep -q 'k8s-app: kube-dns' "$T/applied"
  grep -q 'kubernetes.io/metadata.name: monitoring' "$T/applied"
  grep -q 'podSelector: { matchLabels: { app: timescaledb } }' "$T/applied"
  run grep -c '0.0.0.0/0' "$T/applied"
  [ "$output" = 0 ]
}

@test "the sidecars still loading dashboards is waited out, not judged" {
  STUB_FIRST='facts: auth=ok dashboards=12 dashboard_uids=d12 datasources=5 datasource_uids=s5 healthy=5 unhealthy=none' \
    run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$T/polls")" = 2 ]
}

@test "a dashboard live has that the copy lacks is a FAIL naming both counts" {
  STUB_COPY='facts: auth=ok dashboards=49 dashboard_uids=d49 datasources=5 datasource_uids=s5 healthy=5 unhealthy=none' \
    run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: dashboards restored=49 live=50"* ]]
}

@test "the same count with other dashboards is a FAIL on the uids" {
  STUB_COPY='facts: auth=ok dashboards=50 dashboard_uids=OTHER datasources=5 datasource_uids=s5 healthy=5 unhealthy=none' \
    run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: dashboard_uids restored=OTHER live=d50"* ]]
}

@test "--break: the TimescaleDB datasource with a wrong password fails its health check, so the rehearsal FAILs" {
  STUB_COPY='facts: auth=ok dashboards=50 dashboard_uids=d50 datasources=5 datasource_uids=s5 healthy=4 unhealthy=efqi782s57fnkf' \
    run bash "$SCRIPT" --break
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL health: datasource efqi782s57fnkf did not pass its health check"* ]]
  [[ "$(cat "$T/pod-args")" == *--break* ]]
}

@test "a copy whose API never answers is a FAIL, after waiting" {
  STUB_COPY='facts: error=dashboards' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL api: the rebuilt Grafana did not answer (dashboards)"* ]]
}

@test "live not answering, or live itself unhealthy, is no verdict" {
  STUB_LIVE='' run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not read live Grafana's facts"* ]]
  STUB_LIVE='facts: auth=ok dashboards=50 dashboard_uids=d50 datasources=5 datasource_uids=s5 healthy=4 unhealthy=tempo' \
    run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"live Grafana has an unhealthy datasource (tempo)"* ]]
}

@test "a pod the builder refuses, or that never runs, is no verdict" {
  STUB_REFUSE=1 run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not build the rehearsal pod"* ]]
  STUB_PHASE=Pending run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"the rehearsal pod is not running (phase 'Pending')"* ]]
}

@test "an unknown argument is a usage error" {
  run bash "$SCRIPT" --brake
  [ "$status" -eq 2 ]
  [[ "$output" == *usage* ]]
}
