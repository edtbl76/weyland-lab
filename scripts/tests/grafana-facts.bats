#!/usr/bin/env bats
# scripts/lib/grafana-restore-rehearsal/grafana_facts.sh (B273 / EMA-380, 2026-12-14): run INSIDE a Grafana container
# (live's, and the rehearsal copy's) with that container's own admin environment. The curl stub returns the shapes live
# Grafana 13.0.1 returned on 2026-12-14: /api/search, /api/datasources, and per-datasource /health ({"status":"OK"}).

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../lib/grafana-restore-rehearsal/grafana_facts.sh"
  cat > "$T/bin/curl" <<'SH'
#!/bin/sh
for a in "$@"; do url="$a"; done
echo "$*" >> "$STUB_DIR/curl-args"
case "$url" in
  *"/api/search"*) [ -n "$STUB_DOWN" ] && exit 22; printf '[{"uid":"d2","title":"B","folderUid":"f1"},{"uid":"d1","title":"A"}]';;
  *"/api/datasources/uid/tsdb/health") [ -n "$STUB_BAD_TSDB" ] && { printf '{"message":"password authentication failed","status":"ERROR"}'; exit 0; }; printf '{"message":"Database Connection OK","status":"OK"}';;
  *"/health") printf '{"message":"Data source is working","status":"OK"}';;
  *"/api/datasources") printf '[{"id":1,"uid":"loki","type":"loki","jsonData":{"derivedFields":[{"datasourceUid":"tempo"}]}},{"id":2,"uid":"tsdb","type":"grafana-postgresql-datasource"}]';;
esac
exit 0
SH
  chmod +x "$T/bin/curl"
  export PATH="$T/bin:$PATH" STUB_DIR="$T" GF_SECURITY_ADMIN_USER=admin-not-real GF_SECURITY_ADMIN_PASSWORD=pw-not-real
}

hash_of() { printf '%s\n' "$@" | sha256sum | cut -c1-12; }

@test "dashboards and datasources by uid, and every datasource's health check" {
  run sh "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "facts: auth=ok dashboards=2 dashboard_uids=$(hash_of d1 d2) datasources=2 datasource_uids=$(hash_of loki tsdb) healthy=2 unhealthy=none" ]
}

@test "a datasource whose health check is not OK is named" {
  STUB_BAD_TSDB=1 run sh "$SCRIPT"
  [[ "$output" == *"healthy=1 unhealthy=tsdb" ]]
}

@test "an API that does not answer is an error fact, never zero dashboards" {
  STUB_DOWN=1 run sh "$SCRIPT"
  [ "$output" = "facts: error=dashboards" ]
}

@test "the admin credential goes to curl from the container's own environment, never printed" {
  run sh "$SCRIPT"
  [[ "$output" != *pw-not-real* ]]
  grep -q -- '-u admin-not-real:pw-not-real' "$T/curl-args"
}
