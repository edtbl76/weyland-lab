#!/usr/bin/env bats
# scripts/dify-restore-rehearsal.sh (B273 / EMA-380, 2026-12-12) — Dify's application-level restore rehearsal. These pin
# its DECISIONS with a stub kubectl: the live token count and image digest, the pod's phase and the check's log all come
# from env. Only a Succeeded pod whose check found encrypted credentials, decrypted every one, and found as many as live
# holds is a pass. The real RUN is recorded in docs/dr.md (row "Dify").

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin"
  SCRIPT="$BATS_TEST_DIRNAME/../dify-restore-rehearsal.sh"
  cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
case "$*" in
  *" exec "*) cat >/dev/null; printf '%s\n' "${STUB_LIVE-3}";;
  *imageID*) printf '%s' "${STUB_IMAGE-registry.weyland.lab/dify-api@sha256:aaaa}";;
  *status.phase*) printf '%s' "${STUB_PHASE:-Succeeded}";;
  *" logs "*) printf '%b' "${STUB_LOG-}";;
  *"apply -f -"*) cat >> "$STUB_DIR/applied.yaml";;
  *) cat >/dev/null 2>&1 </dev/null;;
esac
exit 0
SH
  chmod +x "$T/bin/kubectl"
  printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"; chmod +x "$T/bin/sleep"
  export PATH="$T/bin:$PATH" STUB_DIR="$T"
  GOOD='dump: weyland-all-20261212.sql.gz\nrestore errors: 0\nkey-copy: 2026-12-12 03:30 keys=1\nfound=3 decrypted=3 tenants=1 errors=\n'
}

@test "every token decrypted and the count matches live is REHEARSAL OK" {
  STUB_LOG="$GOOD" run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"REHEARSAL OK tokens=3 tenants=1"* ]]
  [[ "$output" == *"weyland-all-20261212"* ]]
}

@test "a token that fails to decrypt is REHEARSAL FAIL decrypt, with the error class" {
  STUB_LOG='restore errors: 0\nfound=3 decrypted=0 tenants=1 errors=PrivkeyNotFoundError:3\n' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL decrypt: PrivkeyNotFoundError:3"* ]]
}

@test "no encrypted credential in the restored database is a FAIL, never a pass over nothing" {
  STUB_LIVE=0 STUB_LOG='restore errors: 0\nfound=0 decrypted=0 tenants=0 errors=\n' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL found:"* ]]
}

@test "a database restored with errors is REHEARSAL FAIL restore, even if tokens decrypt" {
  STUB_LOG='restore errors: 2\nfound=3 decrypted=3 tenants=1 errors=\n' run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL restore: 2 errors"* ]]
}

@test "fewer tokens restored than live holds is REHEARSAL FAIL count" {
  STUB_LIVE=4 STUB_LOG="$GOOD" run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL count: restored 3, live 4"* ]]
}

@test "a pod that failed before printing a result is exit 2, named" {
  STUB_PHASE=Failed STUB_LOG='Traceback: boom\n' run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"phase 'Failed'"* ]]
}

@test "a result with no restore line is exit 2 (the database half did not report)" {
  STUB_LOG='found=3 decrypted=3 tenants=1 errors=\n' run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no restore line"* ]]
}

@test "an empty log is exit 2" {
  STUB_LOG='' run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no result line"* ]]
}

@test "an unreadable live count is exit 2 before anything is created" {
  STUB_LIVE='' run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"live token count"* ]]
  [ ! -s "$T/applied.yaml" ]
}

@test "a live image without a digest is exit 2 (the rehearsal pins by digest)" {
  STUB_IMAGE='registry.weyland.lab/dify-api:1.20.0' run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"digest"* ]]
}

@test "the pod runs the live image by digest, on mother, with egress denied" {
  STUB_LOG="$GOOD" run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'image: registry.weyland.lab/dify-api@sha256:aaaa' "$T/applied.yaml"
  grep -q 'nodeName: mother' "$T/applied.yaml"
  grep -q 'kind: NetworkPolicy' "$T/applied.yaml"
  grep -q 'policyTypes: \[Ingress, Egress\]' "$T/applied.yaml"
  grep -q 'readOnly: true' "$T/applied.yaml"
}

@test "the default run restores the private keys; --no-key leaves them out" {
  STUB_LOG="$GOOD" run bash "$SCRIPT"
  grep -q 'privkeys' "$T/applied.yaml"
  rm -f "$T/applied.yaml"
  STUB_LOG='restore errors: 0\nfound=3 decrypted=0 tenants=1 errors=PrivkeyNotFoundError:3\n' run bash "$SCRIPT" --no-key
  [ "$status" -eq 1 ]
  [ -s "$T/applied.yaml" ]
  run grep -c 'cp -a /backup/minio/dify/privkeys' "$T/applied.yaml"
  [ "$output" = "0" ]   # bash's `! cmd` never fails a bats test, so count the matches instead
}

@test "an unknown argument is a usage error, exit 2" {
  run bash "$SCRIPT" --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage:"* ]]
}
