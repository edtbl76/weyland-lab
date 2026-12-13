#!/usr/bin/env bats
# scripts/sqlite-restore-rehearsal.sh (B273 / EMA-380, 2026-12-12) — the application-level restore rehearsal for the
# apps whose whole state is one SQLite file. These pin its DECISIONS with stubs: kubectl (the restored app's facts, the
# backup copy's log, the live image) and python3 (the live app's facts). Only a restored app that accepted the
# credential and reports the same facts as live is a pass. The real RUNs are recorded in docs/dr.md.

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../sqlite-restore-rehearsal.sh"
  cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
case "$*" in
  *"exec -i deploy/weyland-guard"*) cat > "$STUB_DIR/guard-stdin"; printf '%s\n' "${STUB_LIVE-facts: auth=ok providers=21 provider_names=p virtual_keys=8 vk_names=v mcp_clients=11 mcp_names=m}";;
  *" exec "*) cat > "$STUB_DIR/exec-stdin"; printf '%s\n' "${STUB_RESTORED-facts: auth=ok user=u repos=8 secrets=17 secret_names=abc crons=1}";;
  *imageID*) printf '%s' "${STUB_IMAGE-docker.io/woodpeckerci/woodpecker-server@sha256:bbbb}";;
  *"status.phase"*) printf '%s' "${STUB_PHASE:-Running}";;
  *" logs "*) printf '%b' "${STUB_COPYLOG-backup: 20261212T045000Z counts=users:1\n}";;
  *"apply -f -"*) cat >> "$STUB_DIR/applied.yaml";;
  *) cat >/dev/null 2>&1 </dev/null;;
esac
exit 0
SH
  cat > "$T/bin/python3" <<'SH'
#!/bin/sh
cat > "$STUB_DIR/live-stdin"
printf '%s\n' "${STUB_LIVE-facts: auth=ok user=u repos=8 secrets=17 secret_names=abc crons=1}"
SH
  chmod +x "$T/bin/kubectl" "$T/bin/python3"
  printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"; chmod +x "$T/bin/sleep"
  export PATH="$T/bin:$PATH" STUB_DIR="$T"
  export WOODPECKER_TOKEN="tok-not-real-123" WOODPECKER_SERVER="https://woodpecker.example"
}

@test "a restored app that accepts the credential and matches live is REHEARSAL OK" {
  run bash "$SCRIPT" woodpecker
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=woodpecker backup=20261212T045000Z"* ]]
  [[ "$output" == *"repos=8"* ]]
}

@test "the credential reaches both checks on stdin and is never printed or put in the manifest" {
  run bash "$SCRIPT" woodpecker
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx 'tok-not-real-123' "$T/exec-stdin"
  grep -qx 'tok-not-real-123' "$T/live-stdin"
  [[ "$output" != *"tok-not-real-123"* ]]
  run grep -c 'tok-not-real-123' "$T/applied.yaml"
  [ "$output" = "0" ]
}

@test "a restored app that refuses the credential is REHEARSAL FAIL auth" {
  STUB_RESTORED='facts: auth=fail:401' run bash "$SCRIPT" woodpecker
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL auth: the restored woodpecker refused the credential (401)"* ]]
}

@test "a restored app that never starts is REHEARSAL FAIL start" {
  STUB_RESTORED='facts: start=fail' run bash "$SCRIPT" woodpecker
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL start"* ]]
}

@test "an API error from the restored app is a FAIL, never a pass" {
  STUB_RESTORED='facts: error=HTTPError:500' run bash "$SCRIPT" woodpecker
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL api: HTTPError:500"* ]]
}

@test "a fact that differs from live is REHEARSAL FAIL facts, naming the key and both values" {
  STUB_RESTORED='facts: auth=ok user=u repos=7 secrets=17 secret_names=abc crons=1' run bash "$SCRIPT" woodpecker
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: repos restored=7 live=8"* ]]
}

@test "a fact missing from the restored answer is a FAIL" {
  STUB_RESTORED='facts: auth=ok user=u repos=8 secrets=17 secret_names=abc' run bash "$SCRIPT" woodpecker
  [ "$status" -eq 1 ]
  [[ "$output" == *"crons restored= live=1"* ]]
}

@test "no facts line from the restored app is exit 2" {
  STUB_RESTORED='' run bash "$SCRIPT" woodpecker
  [ "$status" -eq 2 ]
  [[ "$output" == *"no facts from the restored app"* ]]
}

@test "live facts that are not auth=ok are exit 2: nothing to compare against" {
  STUB_LIVE='facts: auth=fail:401' run bash "$SCRIPT" woodpecker
  [ "$status" -eq 2 ]
  [[ "$output" == *"live"* ]]
  [ ! -s "$T/applied.yaml" ]
}

@test "no backup copied (no complete backup dir) is exit 2" {
  STUB_COPYLOG='NO BACKUP: no directory with manifest.json under /backup/woodpecker\n' run bash "$SCRIPT" woodpecker
  [ "$status" -eq 2 ]
  [[ "$output" == *"no backup was copied"* ]]
}

@test "a live image without a digest is exit 2" {
  STUB_IMAGE='docker.io/woodpeckerci/woodpecker-server:v3' run bash "$SCRIPT" woodpecker
  [ "$status" -eq 2 ]
  [[ "$output" == *"digest"* ]]
}

@test "the pod runs the live image by digest on mother, with all traffic denied and the backup read-only" {
  run bash "$SCRIPT" woodpecker
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'image: docker.io/woodpeckerci/woodpecker-server@sha256:bbbb' "$T/applied.yaml"
  grep -q 'nodeName: mother' "$T/applied.yaml"
  grep -q 'policyTypes: \[Ingress, Egress\]' "$T/applied.yaml"
  grep -q 'claimName: woodpecker-backup, readOnly: true' "$T/applied.yaml"
  grep -q 'namespace: woodpecker' "$T/applied.yaml"
}

@test "--break restores the backup with the app's key table emptied" {
  STUB_RESTORED='facts: auth=fail:401' STUB_COPYLOG='backup: 20261212T045000Z counts={} --break: emptied users\n' run bash "$SCRIPT" woodpecker --break
  [ "$status" -eq 1 ]
  grep -q 'name: BREAK, value: "users"' "$T/applied.yaml"
  [[ "$output" == *"REHEARSAL FAIL auth"* ]]
}

@test "an unknown app or argument is a usage error, exit 2" {
  run bash "$SCRIPT" nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
  run bash "$SCRIPT" woodpecker --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}

B_OK='facts: auth=ok providers=21 provider_names=p virtual_keys=8 vk_names=v mcp_clients=11 mcp_names=m'

@test "bifrost: live is read inside weyland-guard and the token comes from its cluster Secret, never from rogueone" {
  unset WOODPECKER_TOKEN
  STUB_RESTORED="$B_OK" STUB_COPYLOG='backup: 20261212T045500Z counts={}\n' run bash "$SCRIPT" bifrost
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=bifrost backup=20261212T045500Z providers=21"* ]]
  grep -q 'facts.py' "$T/guard-stdin" || grep -q 'def bifrost' "$T/guard-stdin"   # facts.py is piped into the guard pod
  grep -q 'secretKeyRef: { name: bifrost-setup-token, key: BIFROST_SETUP_TOKEN }' "$T/applied.yaml"
  grep -q 'claimName: bifrost-backup, readOnly: true' "$T/applied.yaml"
  [ ! -s "$T/exec-stdin" ]   # nothing is fed to the restored check: the token is already in its env
}

@test "bifrost on an empty database serves no providers: REHEARSAL FAIL facts" {
  STUB_RESTORED='facts: auth=ok providers=0 provider_names=e virtual_keys=0 vk_names=e mcp_clients=0 mcp_names=e' \
    STUB_COPYLOG='backup: 20261212T045500Z counts={} --break: emptied config_providers\n' run bash "$SCRIPT" bifrost --break
  [ "$status" -eq 1 ]
  grep -q 'name: BREAK, value: "config_providers"' "$T/applied.yaml"
  [[ "$output" == *"REHEARSAL FAIL facts: providers restored=0 live=21"* ]]
}

@test "uptime-kuma: every push token is fed to the RESTORED Kuma; live is never pushed" {
  export KUMA_A_PUSH_URL='https://kuma.example/api/push/aaa?status=up' KUMA_B_PUSH_URL='https://kuma.example/api/push/bbb'
  STUB_RESTORED='facts: auth=ok pushes=2 accepted=2' STUB_COPYLOG='backup: 20261212T045802Z counts={}\n' \
    run bash "$SCRIPT" uptime-kuma
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=uptime-kuma backup=20261212T045802Z pushes=2 accepted=2"* ]]
  grep -q 'api/push/aaa' "$T/exec-stdin"
  grep -q 'api/push/bbb' "$T/exec-stdin"
  [ ! -e "$T/live-stdin" ]   # python3 (the live check) never ran
  [[ "$output" != *"aaa"* ]]
}

@test "uptime-kuma: a token the restored Kuma refuses is REHEARSAL FAIL facts" {
  export KUMA_A_PUSH_URL='https://kuma.example/api/push/aaa' KUMA_B_PUSH_URL='https://kuma.example/api/push/bbb'
  STUB_RESTORED='facts: auth=ok pushes=2 accepted=0' STUB_COPYLOG='backup: 20261212T045802Z counts={} --break: emptied monitor\n' \
    run bash "$SCRIPT" uptime-kuma --break
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: accepted restored=0 live=2"* ]]
  grep -q 'name: BREAK, value: "monitor"' "$T/applied.yaml"
}

W_LIVE='facts: auth=ok users=2 chats=16 models=9 model_ids=m ollama_urls=o tool_servers=3 files=1 files_readable=1'
W_COPY='backup: 20261212T044500Z counts={"chat": 15, "user": 2}\n'

@test "open-webui: chats are checked against the backup's manifest, so a chat added since the backup is not a FAIL" {
  export OPEN_WEBUI_API_KEY=sk-not-real
  STUB_LIVE="$W_LIVE" STUB_COPYLOG="$W_COPY" \
    STUB_RESTORED='facts: auth=ok users=2 chats=15 models=9 model_ids=m ollama_urls=o tool_servers=3 files=1 files_readable=1' \
    run bash "$SCRIPT" open-webui
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK app=open-webui backup=20261212T044500Z"* ]]
  grep -q 'sk-not-real' "$T/live-stdin"
}

@test "open-webui: restored chats that differ from the manifest are REHEARSAL FAIL facts" {
  export OPEN_WEBUI_API_KEY=sk-not-real
  STUB_LIVE="$W_LIVE" STUB_COPYLOG="$W_COPY" \
    STUB_RESTORED='facts: auth=ok users=2 chats=14 models=9 model_ids=m ollama_urls=o tool_servers=3 files=1 files_readable=1' \
    run bash "$SCRIPT" open-webui
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL facts: chats restored=14 manifest=15"* ]]
}

@test "open-webui: a manifest without the count a fact needs is exit 2, never a skipped check" {
  export OPEN_WEBUI_API_KEY=sk-not-real
  STUB_LIVE="$W_LIVE" STUB_COPYLOG='backup: 20261212T044500Z counts={"user": 2}\n' \
    STUB_RESTORED='facts: auth=ok users=2 chats=15 models=9 model_ids=m ollama_urls=o tool_servers=3 files=1 files_readable=1' \
    run bash "$SCRIPT" open-webui
  [ "$status" -eq 2 ]
  [[ "$output" == *"manifest has no count for chat"* ]]
}

@test "open-webui: a file whose content did not restore is a FAIL" {
  export OPEN_WEBUI_API_KEY=sk-not-real
  STUB_LIVE="$W_LIVE" STUB_COPYLOG="$W_COPY" \
    STUB_RESTORED='facts: auth=ok users=2 chats=15 models=9 model_ids=m ollama_urls=o tool_servers=3 files=1 files_readable=0' \
    run bash "$SCRIPT" open-webui
  [ "$status" -eq 1 ]
  [[ "$output" == *"files_readable restored=0 live=1"* ]]
}
