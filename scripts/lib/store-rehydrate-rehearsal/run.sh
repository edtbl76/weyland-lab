#!/bin/sh
# The rehearsal pod's loader container (scripts/store-rehydrate-rehearsal.sh, B273 / EMA-380): materialize the live
# loader assets ($ASSETS) into the empty sidecar store, then count every table of $DATASETS. The counts print even when
# the load failed, so the verdict can name what is missing; the container exits non-zero if either step failed.
# ONE asset per run, in order, as live runs them (each domain's hydrate job is its own run): selected together, the
# executor ran all four Qdrant loads at once and their embeddings killed the loader (exit 137, 2026-12-16).
# Tests: scripts/tests/store-rehydrate-run.bats.
echo "assets: $ASSETS"
loaded=0
for asset in $(echo "$ASSETS" | tr ',' ' '); do
  dagster asset materialize -m weyland_pipeline.definitions --select "$asset" || loaded=1
done
if [ "$loaded" = 0 ]; then echo "materialize: ok"; else echo "materialize: failed"; fi
# shellcheck disable=SC2086  # DATASETS is a space-separated list of dataset names, one argument each
python3 /rehearsal/store_counts.py counts "$STORE" $DATASETS || exit 2
exit "$loaded"
