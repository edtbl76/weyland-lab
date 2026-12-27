#!/usr/bin/env bash
# langfuse-context-tokens.sh — input tokens per LLM call, by trace name and model, from Langfuse (B255, 2026-11-20).
# Shows how big each AI surface's context is in real requests (operator, Realm, tool-server RAG, ...).
# Reads Langfuse's v4 table `events_full` (B276: v3's `traces`/`observations` stop growing in events_only). A
# generation is named by its trace's root span: `trace_name` is empty on spans ingested over OpenTelemetry, and the
# root's name is the v3 trace name (same rows as the v3 query, checked 2026-12-26). Prints token counts only. The ClickHouse password is read from the cluster
# Secret into a variable and never printed. Usage: langfuse-context-tokens.sh [days, default 7]
# Runbook: docs/runbooks/langfuse.md § Context size per surface.
set -euo pipefail
DAYS="${1:-7}"
case "$DAYS" in ''|*[!0-9]*) echo "usage: langfuse-context-tokens.sh [days]" >&2; exit 2 ;; esac
CHP="$(kubectl -n data-mesh get secret clickhouse-users -o jsonpath='{.data.weyland-users\.xml}' | base64 -d | grep -oP '(?<=<password>)[^<]+')"
[ -n "$CHP" ] || { echo "could not read the ClickHouse password from data-mesh/clickhouse-users" >&2; exit 2; }
kubectl -n data-mesh exec -i deploy/clickhouse -- clickhouse-client --user default --password "$CHP" \
  --format PrettyCompactMonoBlock --query "
SELECT r.name AS trace, o.provided_model_name AS model, count() AS calls,
       round(avg(o.usage_details['input'])) AS avg_in,
       round(quantile(0.95)(o.usage_details['input'])) AS p95_in,
       max(o.usage_details['input']) AS max_in
FROM langfuse.events_full o FINAL
LEFT JOIN (SELECT project_id, trace_id, any(name) AS name FROM langfuse.events_full FINAL
           WHERE parent_span_id = '' AND start_time > now() - INTERVAL $((DAYS + 1)) DAY
           GROUP BY project_id, trace_id) r ON r.project_id = o.project_id AND r.trace_id = o.trace_id
WHERE o.type = 'GENERATION' AND o.start_time > now() - INTERVAL ${DAYS} DAY AND o.usage_details['input'] > 0
GROUP BY trace, model ORDER BY calls DESC LIMIT 30"
