#!/usr/bin/env bats
# scripts/lib/store-rehydrate-rehearsal/run.sh: the rehearsal pod's loader container (B273 / EMA-380). It materializes
# live's load assets ONE AT A TIME, as live runs them (each domain's hydrate job is its own run, at most 2 at once, B123):
# the first Qdrant rehearsal (2026-12-16) selected all four in one materialize, whose executor ran them together, and
# three bge embeddings at once killed the 8Gi loader (exit 137). Then it counts. Stubs: dagster, python3.

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  RUN="$BATS_TEST_DIRNAME/../lib/store-rehydrate-rehearsal/run.sh"
  export STUB_DIR="$T" PATH="$T/bin:$PATH" STORE=qdrant DATASETS="big_five gtzan"
  export ASSETS="datasets_health_qdrant_load,datasets_music_qdrant_load"
  cat > "$T/bin/dagster" <<'SH'
#!/bin/sh
echo "$*" >> "$STUB_DIR/materialized"
case "$*" in *"--select ${STUB_FAIL_ASSET:-none}"*) exit 1;; esac
exit 0
SH
  cat > "$T/bin/python3" <<'SH'
#!/bin/sh
echo "$*" > "$STUB_DIR/counted"
[ -n "${STUB_COUNT_FAILS:-}" ] && exit 2
echo "counts: datasets_health_big_five=5"
SH
  chmod +x "$T/bin/dagster" "$T/bin/python3"
}

@test "each asset is materialized in its own run, in order" {
  run sh "$RUN"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$T/materialized")" -eq 2 ]
  [ "$(sed -n 1p "$T/materialized")" = "asset materialize -m weyland_pipeline.definitions --select datasets_health_qdrant_load" ]
  [ "$(sed -n 2p "$T/materialized")" = "asset materialize -m weyland_pipeline.definitions --select datasets_music_qdrant_load" ]
  [[ "$output" == *"assets: datasets_health_qdrant_load,datasets_music_qdrant_load"* ]]   # what the script compares
  [[ "$output" == *"materialize: ok"* ]]
  [[ "$output" == *"counts: datasets_health_big_five=5"* ]]
}

@test "one failed asset fails the load, the rest still run, and the store is still counted" {
  STUB_FAIL_ASSET=datasets_health_qdrant_load run sh "$RUN"
  [ "$status" -eq 1 ]
  [ "$(wc -l < "$T/materialized")" -eq 2 ]
  [[ "$output" == *"materialize: failed"* ]]
  [[ "$output" != *"materialize: ok"* ]]
  [ "$(cat "$T/counted")" = "/rehearsal/store_counts.py counts qdrant big_five gtzan" ]
}

@test "a store that cannot be counted exits 2" {
  STUB_COUNT_FAILS=1 run sh "$RUN"
  [ "$status" -eq 2 ]
}
