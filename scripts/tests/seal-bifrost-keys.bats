#!/usr/bin/env bats
# B217 archive step (2027-01-01): nodes/mother/lab/weyland-platform/scripts/seal_bifrost_keys.sh seals the shared
# provider-key Secret `bifrost-provider-keys` from the gitignored scripts/.env. Since B217 Bifrost reaches Anthropic
# on workload identity and the static Anthropic keys are archived, so the script must never seal ANTHROPIC_API_KEY
# again, even if an old ANTHROPIC_BIFROST_KEY or ANTHROPIC_API_KEY line is still in .env. OPENAI_BIFROST_KEY stays
# required. kubectl/kubeseal are stubs that record what they were given; SEAL_OUT keeps the run off the real file.

setup() {
  load helper
  SCRIPT="$REPO_ROOT/nodes/mother/lab/weyland-platform/scripts/seal_bifrost_keys.sh"
  T="$(mktemp -d)"; mkdir -p "$T/bin"
  cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_DIR/kubectl.args"
printf 'kind: Secret\n'
SH
  cat > "$T/bin/kubeseal" <<'SH'
#!/bin/sh
cat >/dev/null; printf 'kind: SealedSecret\nencryptedData: SEALED\n'
SH
  chmod +x "$T/bin/kubectl" "$T/bin/kubeseal"
  export PATH="$T/bin:$PATH" STUB_DIR="$T" SEAL_OUT="$T/out.yaml" BIFROST_ENV_FILE="$T/.env"
}

teardown() { rm -rf "$T"; }

@test "seals without any Anthropic key and keeps OpenAI under its Bifrost name" {
  printf '%s\n' 'OPENAI_BIFROST_KEY=sk-openai-bf' 'GEMINI_API_KEY=g-1' > "$T/.env"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q "encryptedData: SEALED" "$T/out.yaml"
  grep -q -- "--from-literal=OPENAI_API_KEY=sk-openai-bf" "$T/kubectl.args"
  grep -q -- "--from-literal=GEMINI_API_KEY=g-1" "$T/kubectl.args"
  ! grep -q "ANTHROPIC" "$T/kubectl.args"
}

@test "an old Anthropic line left in .env is still never sealed" {
  printf '%s\n' 'OPENAI_BIFROST_KEY=sk-openai-bf' 'ANTHROPIC_BIFROST_KEY=sk-ant-old' 'ANTHROPIC_API_KEY=sk-ant-other' > "$T/.env"
  run bash "$SCRIPT"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  ! grep -q "ANTHROPIC\|sk-ant-" "$T/kubectl.args"
}

@test "a missing OPENAI_BIFROST_KEY stops the run, names it, and writes nothing" {
  printf '%s\n' 'GEMINI_API_KEY=g-1' > "$T/.env"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"OPENAI_BIFROST_KEY"* ]]
  [ ! -e "$T/out.yaml" ]
}
