#!/bin/sh
# B273 (EMA-380, 2026-12-14): Grafana's facts, read INSIDE a Grafana container (live's, and the rehearsal copy's) with
# that container's own admin environment (GF_SECURITY_ADMIN_USER / _PASSWORD), so no credential leaves the cluster.
#   kubectl exec -i <grafana pod> -c grafana -- sh -s < grafana_facts.sh
# Prints one line:
#   facts: auth=ok dashboards=N dashboard_uids=<hash> datasources=M datasource_uids=<hash> healthy=K unhealthy=<uids|none>
# or   facts: error=<what did not answer>    (an API that does not answer is never zero dashboards)
# A datasource is healthy only when its /health check, a real query against its backend, says "status":"OK".
set -u
AUTH="$GF_SECURITY_ADMIN_USER:$GF_SECURITY_ADMIN_PASSWORD"
BASE="${GRAFANA_URL:-http://127.0.0.1:3000}"

uids() { grep -o '"uid":"[^"]*"' | cut -d'"' -f4 | LC_ALL=C sort; }
digest() { sha256sum | cut -c1-12; }

dashboards="$(curl -sf -u "$AUTH" "$BASE/api/search?type=dash-db&limit=5000" | uids)" || true
[ -n "$dashboards" ] || { echo "facts: error=dashboards"; exit 0; }
sources="$(curl -sf -u "$AUTH" "$BASE/api/datasources" | uids)" || true
[ -n "$sources" ] || { echo "facts: error=datasources"; exit 0; }

healthy=0; unhealthy=""
for uid in $sources; do
  if curl -s -u "$AUTH" "$BASE/api/datasources/uid/$uid/health" | grep -q '"status":"OK"'; then
    healthy=$((healthy + 1))
  else
    unhealthy="${unhealthy:+$unhealthy,}$uid"
  fi
done

echo "facts: auth=ok dashboards=$(printf '%s\n' "$dashboards" | grep -c .)" \
  "dashboard_uids=$(printf '%s\n' "$dashboards" | digest)" \
  "datasources=$(printf '%s\n' "$sources" | grep -c .) datasource_uids=$(printf '%s\n' "$sources" | digest)" \
  "healthy=$healthy unhealthy=${unhealthy:-none}"
