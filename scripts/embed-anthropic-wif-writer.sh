#!/usr/bin/env bash
# Regenerate the embedded copy of scripts/anthropic_wif_token_writer.py inside the anthropic-wif-writer ConfigMap
# (B217), keeping them byte-identical (anthropic-wif-writer.bats asserts it). Run after editing the script.
# Idempotent: the file is spliced under its data key, replacing whatever sat there up to the next `---`.
#
#   usage: scripts/embed-anthropic-wif-writer.sh
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="$here/nodes/mother/lab/weyland-platform/k8s/bifrost/anthropic-wif-writer.yaml"
SCRIPT="$here/scripts/anthropic_wif_token_writer.py"
for f in "$MANIFEST" "$SCRIPT"; do [ -r "$f" ] || { echo "missing $f" >&2; exit 1; }; done
tmp="$(mktemp)"
awk -v script="$SCRIPT" '
  $0 == "  anthropic_wif_token_writer.py: |" { print; while ((getline line < script) > 0) print (length(line) ? "    " line : ""); close(script); skipping=1; next }
  skipping && $0 == "---" { skipping=0 }
  !skipping { print }
' "$MANIFEST" > "$tmp"
mv "$tmp" "$MANIFEST"
echo "embedded $(wc -l < "$SCRIPT") lines into $(basename "$MANIFEST")"
