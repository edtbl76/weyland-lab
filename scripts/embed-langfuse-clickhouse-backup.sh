#!/usr/bin/env bash
# Regenerate the embedded copy of scripts/langfuse-clickhouse-backup.sh inside its CronJob manifest (the
# `langfuse-clickhouse-backup.sh` data key), keeping it byte-identical (scripts/tests/langfuse-clickhouse-backup.bats
# asserts it). Run after editing the script. Idempotent: the file is spliced under its data key, replacing whatever sat
# there up to the next data key or `---`. Same shape as scripts/embed-sqlite-backup.sh (B272, 2026-12-21).
#
#   usage: scripts/embed-langfuse-clickhouse-backup.sh
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$here/scripts/langfuse-clickhouse-backup.sh"
M="$here/nodes/mother/lab/weyland-platform/k8s/langfuse/clickhouse-backup.yaml"
KEY='  langfuse-clickhouse-backup.sh: |'

[ -r "$SCRIPT" ] || { echo "missing $SCRIPT" >&2; exit 1; }
[ -r "$M" ] || { echo "missing $M" >&2; exit 1; }
grep -qxF "$KEY" "$M" || { echo "no '$KEY' data key in $M" >&2; exit 1; }
tmp="$(mktemp)"
awk -v script="$SCRIPT" -v key="$KEY" '
  function emit(file,  line) { while ((getline line < file) > 0) print (length(line) ? "    " line : ""); close(file) }
  $0 == key { print; emit(script); skipping=1; next }
  skipping && ($0 == "---" || $0 ~ /^  [^ ]/) { skipping=0 }
  !skipping { print }
' "$M" > "$tmp"
mv "$tmp" "$M"
echo "embedded $(wc -l < "$SCRIPT") lines into langfuse/$(basename "$M")"
