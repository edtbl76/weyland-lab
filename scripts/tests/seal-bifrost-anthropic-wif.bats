#!/usr/bin/env bats
# B217 (2026-12-29) — nodes/mother/lab/weyland-platform/scripts/seal_bifrost_anthropic_wif.sh seals the one Secret
# Bifrost's Anthropic workload identity needs, `bifrost-anthropic-wif`, from the gitignored scripts/.env:
#   KC_CLIENT_SECRET (from BIFROST_ANTHROPIC_KC_CLIENT_SECRET) — read by the token writer sidecar
#   ANTHROPIC_WIF_RULE_ID / _ORG_ID / _SERVICE_ACCOUNT_ID / _WORKSPACE_ID — read by Bifrost as env.* references
#     (identifiers, not credentials, but the repo is public, so they are sealed too)
#   BIFROST_MODEL_WATCH_VK — phase 2 (2026-12-30): the anthropic-model-watch CronJob's Bifrost virtual key
# Fail closed: a missing or empty value stops the run naming it, and seals nothing. Values go through stdin, never
# the command line, and are never printed. kubectl/kubeseal are stubs that record what they were given.

setup() {
  load helper
  SCRIPT="$REPO_ROOT/nodes/mother/lab/weyland-platform/scripts/seal_bifrost_anthropic_wif.sh"
  T="$(mktemp -d)"; mkdir -p "$T/bin" "$T/out"
  cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_DIR/kubectl.args"
v="$(cat)"; printf 'kind: Secret\nargs: %s\n' "$*"; printf '%s\n' "$v" > "$STUB_DIR/kubectl.stdin"
SH
  cat > "$T/bin/kubeseal" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_DIR/kubeseal.args"
cat >/dev/null; printf 'kind: SealedSecret\nencryptedData: SEALED\n'
SH
  chmod +x "$T/bin/kubectl" "$T/bin/kubeseal"
  export PATH="$T/bin:$PATH" STUB_DIR="$T" SEAL_OUT_DIR="$T/out" WIF_ENV_FILE="$T/.env"
}

teardown() { rm -rf "$T"; }

full_env() {
  printf '%s\n' 'BIFROST_ANTHROPIC_KC_CLIENT_SECRET=kc-secret-1' 'ANTHROPIC_WIF_RULE_ID=fdrl_x' \
    'ANTHROPIC_WIF_ORG_ID=org-uuid' 'ANTHROPIC_WIF_SERVICE_ACCOUNT_ID=svac_y' 'ANTHROPIC_WIF_WORKSPACE_ID=wrkspc_z' \
    'BIFROST_MODEL_WATCH_VK=sk-bf-watch' > "$T/.env"
}

@test "seals one secret with all six keys through stdin, prints no value" {
  full_env
  run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -f "$T/out/weyland__bifrost-anthropic-wif.yaml" ]
  grep -q "encryptedData: SEALED" "$T/out/weyland__bifrost-anthropic-wif.yaml"
  grep -q "secret generic bifrost-anthropic-wif" "$T/kubectl.args"
  grep -q -- "--from-env-file=/dev/stdin" "$T/kubectl.args"
  for kv in KC_CLIENT_SECRET=kc-secret-1 ANTHROPIC_WIF_RULE_ID=fdrl_x ANTHROPIC_WIF_ORG_ID=org-uuid \
            ANTHROPIC_WIF_SERVICE_ACCOUNT_ID=svac_y ANTHROPIC_WIF_WORKSPACE_ID=wrkspc_z BIFROST_MODEL_WATCH_VK=sk-bf-watch; do
    grep -qx "$kv" "$T/kubectl.stdin" || { echo "stdin lacks $kv"; return 1; }
  done
  ! grep -q "kc-secret-1\|fdrl_x\|org-uuid\|sk-bf-watch" "$T/kubectl.args"     # never on a command line
  [[ "$output" != *"kc-secret-1"* && "$output" != *"fdrl_x"* && "$output" != *"sk-bf-watch"* ]]   # never printed
}

@test "a missing value stops the run, names it, and seals nothing" {
  full_env; sed -i '/ANTHROPIC_WIF_ORG_ID/d' "$T/.env"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ANTHROPIC_WIF_ORG_ID"* ]]
  [ ! -e "$T/out/weyland__bifrost-anthropic-wif.yaml" ]
}

@test "an empty value counts as missing" {
  full_env; sed -i 's/^BIFROST_ANTHROPIC_KC_CLIENT_SECRET=.*/BIFROST_ANTHROPIC_KC_CLIENT_SECRET=/' "$T/.env"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"BIFROST_ANTHROPIC_KC_CLIENT_SECRET"* ]]
}

@test "a value holding a newline is refused (it would split the env file)" {
  full_env; printf 'ANTHROPIC_WIF_WORKSPACE_ID="a\nb"\n' >> "$T/.env"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"ANTHROPIC_WIF_WORKSPACE_ID"* ]]
  [ ! -e "$T/out/weyland__bifrost-anthropic-wif.yaml" ]
}

@test "no .env is exit 2, not a seal of nothing" {
  run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *".env"* ]]
}

@test "the model watch's virtual key is required too" {
  full_env; sed -i '/BIFROST_MODEL_WATCH_VK/d' "$T/.env"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"BIFROST_MODEL_WATCH_VK"* ]]
  [ ! -e "$T/out/weyland__bifrost-anthropic-wif.yaml" ]
}
