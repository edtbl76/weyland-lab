#!/usr/bin/env bats
# Tests for scripts/dify-smoke.sh (B161, 2026-12-09): the rogueone wrapper that pipes scripts/dify_smoke.py into the
# dify-api pod. Pinned here: its decisions. Arguments; credentials that are missing or empty; credentials travelling on
# stdin, never in argv; the app YAML sent only with --install; and the verdict read from the printed line, never from
# kubectl's exit status. kubectl is a stub that records what it was given. The Python side's verdicts are in
# test_dify_smoke.py.

setup() {
  SCRIPT="$BATS_TEST_DIRNAME/../dify-smoke.sh"
  STUB="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$STUB"
  export DIFY_SMOKE_ENV_FILE="$BATS_TEST_TMPDIR/env"
  printf 'DIFY_ADMIN_EMAIL=owner@example.test\nDIFY_ADMIN_PASSWORD=s3cret-pw-value\n' > "$DIFY_SMOKE_ENV_FILE"
  # Default stub: record argv and stdin, then print what $STUB_OUT holds and exit $STUB_RC.
  cat > "$STUB/kubectl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$BATS_TEST_TMPDIR/argv"
cat > "$BATS_TEST_TMPDIR/stdin"
[ -z "${STUB_OUT:-}" ] || printf '%s\n' "$STUB_OUT"
exit "${STUB_RC:-0}"
EOF
  chmod +x "$STUB/kubectl"
  export PATH="$STUB:$PATH"
}

@test "an unknown argument prints the usage and exits 2 without calling kubectl" {
  run bash "$SCRIPT" --bogus
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: dify-smoke.sh [--install]"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/argv" ]
}

@test "an empty password fails before kubectl runs, naming the variable" {
  printf 'DIFY_ADMIN_EMAIL=owner@example.test\nDIFY_ADMIN_PASSWORD=\n' > "$DIFY_SMOKE_ENV_FILE"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL input: DIFY_ADMIN_PASSWORD is empty or missing"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/argv" ]
}

@test "an unreadable env file fails, naming the file" {
  export DIFY_SMOKE_ENV_FILE="$BATS_TEST_TMPDIR/nope"
  run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL input: cannot read $BATS_TEST_TMPDIR/nope"* ]]
}

@test "an OK line from the pod exits 0, and the password went on stdin, never in argv" {
  STUB_OUT="dify-smoke: OK app=x chat=1.0s tokens=38 file=round-trip (24 bytes) conversation=deleted" run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"dify-smoke: OK "* ]]
  ! grep -q "s3cret-pw-value" "$BATS_TEST_TMPDIR/argv"
  [ "$(sed -n 2p "$BATS_TEST_TMPDIR/stdin")" = "s3cret-pw-value" ]
  [[ "$output" != *"s3cret-pw-value"* ]]
}

@test "it execs into the api container of dify-api in namespace dify, with no --install on a plain run" {
  STUB_OUT="dify-smoke: OK app=x" run bash "$SCRIPT"
  grep -qx -- "-n" "$BATS_TEST_TMPDIR/argv"
  grep -qx -- "deploy/dify-api" "$BATS_TEST_TMPDIR/argv"
  grep -qx -- "api" "$BATS_TEST_TMPDIR/argv"
  ! grep -qx -- "--install" "$BATS_TEST_TMPDIR/argv"
  ! grep -q "kind: app" "$BATS_TEST_TMPDIR/stdin"
}

@test "--install sends the app YAML after the credentials and passes --install to the pod" {
  STUB_OUT="dify-smoke: OK app=x" run bash "$SCRIPT" --install
  [ "$status" -eq 0 ]
  [ "$(tail -n 1 "$BATS_TEST_TMPDIR/argv")" = "--install" ]
  [ "$(sed -n 1p "$BATS_TEST_TMPDIR/stdin")" = "owner@example.test" ]
  grep -q "^kind: app$" "$BATS_TEST_TMPDIR/stdin"
  grep -q "name: weyland-smoke" "$BATS_TEST_TMPDIR/stdin"
}

@test "a FAIL line exits 1 even though kubectl exited 0" {
  STUB_OUT="dify-smoke: FAIL chat: HTTP 200 but 0 tokens used: no model answered" STUB_RC=0 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL chat"* ]]
}

@test "kubectl failing with no output exits 1 (no verdict is not a pass)" {
  STUB_RC=1 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
}

@test "the Python file it sends is the repo's dify_smoke.py, passed as the -c program" {
  STUB_OUT="dify-smoke: OK app=x" run bash "$SCRIPT"
  grep -q "^class SmokeFail(Exception):" "$BATS_TEST_TMPDIR/argv"
}
