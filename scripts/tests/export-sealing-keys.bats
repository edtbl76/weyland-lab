#!/usr/bin/env bats
# export-sealing-keys.sh (B273, 2026-12-20) — the nightly restic backup exports the SealedSecrets controller's keys into
# a folder it backs up, so the keys get the same nightly, versioned, two-machine copy as everything else on rogueone.
# Before this nothing copied them: they lived only in the cluster's own datastore on mother.
# kubectl is stubbed with fake keys; the assertions are on the verdict and on what lands on disk.
# Fail closed: no keys, a key without its private half, or a kubectl error is never a successful export, and a failed
# export never overwrites the last good one.

setup() {
  load helper
  setup_stubs
  X="$REPO_ROOT/nodes/rogueone/backup/export-sealing-keys.sh"
  DEST="$(mktemp -d)/escrow"
  OUT="$DEST/sealed-secrets-key.backup.yaml"
}
teardown() { teardown_stubs; rm -rf "$(dirname "$DEST")"; }

kubectl_returns() { stub kubectl 0 "$(cat "$FIXTURES/sealing-keys/$1")"; }

@test "exports every key to the backed-up folder, readable only by the owner, and prints the count, never a key" {
  kubectl_returns two-keys.yaml
  run bash "$X" "$DEST"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"exported 2 sealing keys"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"RkFLRS1LRVkt"* ]] || { echo "key material printed: $output"; return 1; }
  [ "$(grep -c 'tls.key:' "$OUT")" -eq 2 ]
  [ "$(stat -c '%a' "$OUT")" = "600" ]
  called_with kubectl '-n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml'
}

@test "kubectl fails -> exit 1 naming kubectl, and the last good export is kept" {
  mkdir -p "$DEST"; echo "LAST-GOOD" > "$OUT"
  stub kubectl 1 'error: You must be logged in to the server'
  run bash "$X" "$DEST"
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"kubectl"* ]] || { echo "$output"; return 1; }
  [ "$(cat "$OUT")" = "LAST-GOOD" ]
}

@test "no keys returned -> exit 1 (an empty export is not a backup), and the last good export is kept" {
  mkdir -p "$DEST"; echo "LAST-GOOD" > "$OUT"
  stub kubectl 0 'apiVersion: v1
items: []
kind: List'
  run bash "$X" "$DEST"
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"no sealing keys"* ]] || { echo "$output"; return 1; }
  [ "$(cat "$OUT")" = "LAST-GOOD" ]
}

@test "a key without its private half -> exit 1 (it could not decrypt anything)" {
  kubectl_returns key-without-private-key.yaml
  run bash "$X" "$DEST"
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
  [[ "$output" == *"2 keys but 1 private"* ]] || { echo "$output"; return 1; }
  [ ! -e "$OUT" ]
}

@test "no destination given -> exit 2 with usage" {
  run bash "$X"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"usage"* ]] || { echo "$output"; return 1; }
}

@test "the nightly backup runs the export into a folder it backs up, and a failed export fails the run" {
  B="$REPO_ROOT/nodes/rogueone/backup"
  grep -qE '^~/\.local/share/weyland-escrow([[:space:]]|$)' "$B/backup-paths.conf"
  grep -q 'export-sealing-keys.sh" "$HOME/.local/share/weyland-escrow" || STATUS=failure' "$B/restic-backup.sh"
}
