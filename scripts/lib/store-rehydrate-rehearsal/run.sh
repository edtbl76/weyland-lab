#!/bin/sh
# The rehearsal pod's loader container (scripts/store-rehydrate-rehearsal.sh, B273 / EMA-380): materialize the live
# loader assets ($ASSETS) into the empty sidecar store, then count every table of $DATASETS. The counts print even when
# the load failed, so the verdict can name what is missing; the container exits non-zero if either step failed.
echo "assets: $ASSETS"
if dagster asset materialize -m weyland_pipeline.definitions --select "$ASSETS"; then
  echo "materialize: ok"; loaded=0
else
  echo "materialize: failed"; loaded=1
fi
# shellcheck disable=SC2086  # DATASETS is a space-separated list of dataset names, one argument each
python3 /rehearsal/store_counts.py counts "$STORE" $DATASETS || exit 2
exit "$loaded"
