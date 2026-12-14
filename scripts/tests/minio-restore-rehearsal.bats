#!/usr/bin/env bats
# scripts/minio-restore-rehearsal.sh (B273 / EMA-380, 2026-12-14): the application-level restore rehearsal for the
# MinIO buckets whose consumer is not an app server: aidlc-kb and ai-sessions (the Dagster assets' own readers) and
# tofu-state (tofu). These pin its PLUMBING with stubs: kubectl, python3 (the verdict; its rules are pinned by
# scripts/tests/test_minio_bucket_facts.py) and sh (tofu_facts.sh on rogueone). The real runs are in docs/dr.md.

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../minio-restore-rehearsal.sh"
  cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
case "$*" in
  *"exec -i deploy/dagster-user-code"*) cat > "$STUB_DIR/live-stdin"; echo "$*" > "$STUB_DIR/live-args"; printf '%b' "${STUB_LIVE-manifest: aidlc-kb items=1\na\tx\t\n}";;
  *" exec "*) echo "$*" > "$STUB_DIR/restored-args"; printf '%b' "${STUB_RESTORED-manifest: aidlc-kb items=1\na\tx\t\n}";;
  *"get pv"*) printf '%s' "${STUB_PV-/var/lib/rancher/k3s/storage/pvc-7_minio_minio-backup}";;
  *"get secret minio-creds"*) printf 'root-user-not-real root-pass-not-real';;
  *"create secret"*) cat > "$STUB_DIR/run-secret"; echo "$*" > "$STUB_DIR/run-secret-args";;
  *imageID*) printf '%s' "${STUB_IMAGE-registry.weyland.lab/weyland-dagster-user-code@sha256:7777}";;
  *"status.phase"*) printf '%s' "${STUB_PHASE:-Running}";;
  *"apply -f -"*) cat >> "$STUB_DIR/applied.yaml";;
  *) cat >/dev/null 2>&1 </dev/null;;
esac
exit 0
SH
  cat > "$T/bin/python3" <<'SH'
#!/bin/sh
echo "$*" > "$STUB_DIR/verdict-args"
cp "$4" "$STUB_DIR/verdict-restored" 2>/dev/null; cp "$5" "$STUB_DIR/verdict-live" 2>/dev/null
printf '%s\n' "${STUB_VERDICT-REHEARSAL OK bucket=aidlc-kb items=1 matched=1}"
exit "${STUB_CODE:-0}"
SH
  cat > "$T/bin/sh" <<'SH'
#!/bin/bash
case "$*" in
  *tofu_facts.sh*) echo "$*" > "$STUB_DIR/tofu-live-args"; env | grep -c '^AWS_SECRET_ACCESS_KEY=root-pass-not-real$' > "$STUB_DIR/tofu-live-env"
                   printf '%b' "${STUB_LIVE_TOFU-manifest: tofu-state items=0\n}";;
  *) exec /bin/sh "$@";;
esac
SH
  chmod +x "$T/bin/kubectl" "$T/bin/python3" "$T/bin/sh"
  printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"; chmod +x "$T/bin/sleep"
  export PATH="$T/bin:$PATH" STUB_DIR="$T"
}

@test "aidlc-kb: the live reader reads the mirror through rclone, read-only, with no network; the verdict decides" {
  run bash "$SCRIPT" aidlc-kb
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK bucket=aidlc-kb items=1 matched=1"* ]]
  grep -q 'path: /var/lib/rancher/k3s/storage/pvc-7_minio_minio-backup/minio, type: Directory' "$T/applied.yaml"
  grep -q '{ name: mirror, mountPath: /mirror, readOnly: true }' "$T/applied.yaml"
  grep -q 'image: rclone/rclone:1.76.1@sha256:62dae32d3bf7a5d665b6bdb184ae8a154f94a4ef3481de0172d9f25768166134' "$T/applied.yaml"
  grep -q 'rclone serve s3 .*--read-only /mirror' "$T/applied.yaml"
  grep -q 'image: registry.weyland.lab/weyland-dagster-user-code@sha256:7777' "$T/applied.yaml"
  grep -q 'policyTypes: \[Ingress, Egress\]$' "$T/applied.yaml"   # and no egress rule: nothing leaves the pod
  run grep -c 'egress:' "$T/applied.yaml"
  [ "$output" = 0 ]
  grep -q 'manifest aidlc-kb' "$T/restored-args"
  # the same call as live's: `python -` puts the image's working directory (/app, where weyland_pipeline is) on the
  # import path; `python /rehearsal/x.py` would put /rehearsal there instead (ModuleNotFoundError, 2026-12-14)
  grep -q -- '-c consumer -- sh -c python - manifest aidlc-kb < /rehearsal/bucket_facts.py' "$T/restored-args"
  grep -q 'python - manifest aidlc-kb' "$T/live-args"               # live: the same reader, in live's own pod
  grep -q 'compare aidlc-kb' "$T/verdict-args"
  [ "$(head -1 "$T/verdict-live")" = 'manifest: aidlc-kb items=1' ]
}

@test "the rclone key is made for this run, in a Secret from stdin; no live MinIO credential reaches the pod" {
  run bash "$SCRIPT" ai-sessions
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q '^secret=[0-9a-f]\{48\}$' "$T/run-secret"
  run grep -c 'root-pass-not-real\|root-user-not-real' "$T/applied.yaml"
  [ "$output" = 0 ]
  grep -q 'MINIO_SECRET_KEY, valueFrom: { secretKeyRef: { name: minio-restore-rehearsal, key: secret } }' "$T/applied.yaml"
}

@test "tofu-state: the pinned OpenTofu image reads the copy; live is read by tofu on rogueone, credential by env" {
  STUB_RESTORED='manifest: tofu-state items=0\n' STUB_VERDICT='REHEARSAL OK bucket=tofu-state items=4 matched=4 resources=68' \
    run bash "$SCRIPT" tofu-state
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'image: ghcr.io/opentofu/opentofu:1.12.6@sha256:22cb52f6c5bf5c72a48a8f56d993d8df3e9462b1cdfb5db7e77143c87e8d159f' "$T/applied.yaml"
  grep -q -- '-c consumer -- sh /rehearsal/tofu_facts.sh http://127.0.0.1:9000' "$T/restored-args"
  grep -q 'tofu_facts.sh http://192.168.1.243:30990' "$T/tofu-live-args"
  [ "$(cat "$T/tofu-live-env")" = 1 ]
  run grep -c 'root-pass-not-real' "$T/tofu-live-args"
  [ "$output" = 0 ]
  [ ! -f "$T/live-args" ]                                              # never the Dagster pod for tofu
}

@test "--break serves an empty bucket in place of the mirror, so the consumer reads nothing" {
  STUB_VERDICT="REHEARSAL FAIL facts: the copy holds 0 of live's 511 items" STUB_CODE=1 run bash "$SCRIPT" aidlc-kb --break
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: the copy holds 0"* ]]
  grep -q '{ name: mirror, emptyDir: {} }' "$T/applied.yaml"
  grep -q 'mkdir -p /mirror/aidlc-kb' "$T/applied.yaml"
  run grep -c 'minio-backup' "$T/applied.yaml"
  [ "$output" = 0 ]
}

@test "the verdict's exit code and line are the script's" {
  STUB_VERDICT='NOT A PASS: live returned no manifest' STUB_CODE=2 run bash "$SCRIPT" aidlc-kb
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS: live returned no manifest"* ]]
}

@test "a pod that never runs is no verdict, exit 2, before any comparison" {
  STUB_PHASE=Pending run bash "$SCRIPT" aidlc-kb
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS: the rehearsal pod is not running (phase 'Pending')"* ]]
  [ ! -f "$T/verdict-args" ]
}

@test "no mirror volume or no digest-pinned live image is no verdict, exit 2" {
  STUB_PV='' run bash "$SCRIPT" aidlc-kb
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not find the minio-backup volume"* ]]
  STUB_IMAGE='registry.weyland.lab/weyland-dagster-user-code:latest' run bash "$SCRIPT" aidlc-kb
  [ "$status" -eq 2 ]
  [[ "$output" == *"has no digest to pin"* ]]
}

@test "an unknown bucket or argument is a usage error, exit 2" {
  run bash "$SCRIPT" mlflow
  [ "$status" -eq 2 ]
  [[ "$output" == *usage* ]]
  run bash "$SCRIPT" aidlc-kb --brake
  [ "$status" -eq 2 ]
}
