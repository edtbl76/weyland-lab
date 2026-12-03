#!/usr/bin/env bats
#
# run-lang-scan.sh — the SCAN lane's "missing scanner" guard MUST fail closed.
#
# Two fail-open bugs this suite pins (found during the B153 golden-paths-as-fixtures work):
#
#   1. run_tool matched only the OLD npm strings (`could not determine executable`,
#      `npm ERR! canceled`). Current npm (11) prints
#      `npm error npx canceled due to missing packages and no YES option`, which slipped through and
#      read as an rc=1 FINDING rather than LANE BROKEN — a missing eslint on a golden path sat green.
#
#   2. scan_node/scan_rust/scan_java run their tools with no `set -e` and returned only the LAST
#      run_tool's status, so a missing scanner EARLIER in the sequence was masked by a later one that
#      resolved. The negative case below breaks eslint (not the last tool) while license-checker
#      resolves — pre-fix that returned 0 (green); it must now exit 2.
#
# Same class as the five silent-failure defects in project.md: an absent result must never stand for
# success. Asserts on the LANE BROKEN reason, never just a non-zero status.

load helper

setup() {
  setup_stubs
  SCAN="$REPO_ROOT/scripts/run-lang-scan.sh"
  SANDBOX="$(mktemp -d)"; export SANDBOX
  mkdir -p "$SANDBOX/fix/javascript/node_modules" "$SANDBOX/empty"
  printf '{"name":"fixture"}\n' > "$SANDBOX/fix/javascript/package.json"
  : > "$SANDBOX/fix/javascript/hello.test.js"
  # npm (install/audit) always succeeds; node_modules already present so install is skipped anyway.
  stub npm 0 ""
}

teardown() {
  teardown_stubs
  [ -n "${SANDBOX:-}" ] && [ -d "$SANDBOX" ] && rm -rf "$SANDBOX"
  return 0
}

# A custom npx stub (the `stub` helper answers every call identically; we need it to differ by tool).
write_npx() {
  cat > "$STUB_DIR/npx" <<'NPX_EOF'
#!/usr/bin/env bash
case "$*" in
  *eslint*)          echo 'npm error npx canceled due to missing packages and no YES option: ["eslint@9"]'; exit 1 ;;
  *license-checker*) echo 'clean'; exit 0 ;;
  *)                 echo 'ok'; exit 0 ;;
esac
NPX_EOF
  chmod +x "$STUB_DIR/npx"
}

@test "a scanner npx cannot resolve (CURRENT npm message) fails the lane CLOSED, not as a finding" {
  write_npx
  run env WEYLAND_LANG_FIXTURE_DIR="$SANDBOX/fix" WEYLAND_LANG_SCAN_ROOT="$SANDBOX/empty" \
      bash "$SCAN" javascript
  [ "$status" -eq 2 ]
  [[ "$output" == *"LANE BROKEN"* ]]
  [[ "$output" == *"eslint"* ]]
}

@test "a broken scanner that is NOT the last tool still fails the lane (scan_node aggregates)" {
  # eslint breaks, but license-checker (invoked AFTER it) resolves. Before aggregation the lane read
  # license-checker's exit 0 and went green; it must now propagate the earlier break.
  write_npx
  run env WEYLAND_LANG_FIXTURE_DIR="$SANDBOX/fix" WEYLAND_LANG_SCAN_ROOT="$SANDBOX/empty" \
      bash "$SCAN" javascript
  [ "$status" -eq 2 ]
}

@test "when every scanner resolves, the lane is green (the guard does not over-fail)" {
  # npx resolves everything cleanly.
  cat > "$STUB_DIR/npx" <<'NPX_EOF'
#!/usr/bin/env bash
echo 'ok'; exit 0
NPX_EOF
  chmod +x "$STUB_DIR/npx"
  run env WEYLAND_LANG_FIXTURE_DIR="$SANDBOX/fix" WEYLAND_LANG_SCAN_ROOT="$SANDBOX/empty" \
      bash "$SCAN" javascript
  [ "$status" -eq 0 ]
  [[ "$output" == *"scanners ran"* ]]
}

write_npx_out() { # write_npx_out <exit> <eslint output>: eslint answers with that, verbatim; every other tool is clean
  printf '%s\n' "$2" > "$STUB_DIR/eslint.out"
  cat > "$STUB_DIR/npx" <<NPX_EOF
#!/usr/bin/env bash
case "\$*" in
  *eslint*) cat "$STUB_DIR/eslint.out"; exit $1 ;;
  *)        echo 'clean'; exit 0 ;;
esac
NPX_EOF
  chmod +x "$STUB_DIR/npx"
}

@test "a FINDING whose text says 'not found' is a finding, not a missing scanner (REGRESSION B266: rubocop)" {
  # rubocop printed source snippets of the Ruby golden paths (`raise ApiError.not_found("item #{id} not found")`), and
  # the bare "not found" pattern called a scanner that ran a broken lane.
  write_npx_out 1 "src/app.js:3:7  error  'raise not_found(\"item 9 not found\")' is unused  no-unused-vars"
  run env WEYLAND_LANG_FIXTURE_DIR="$SANDBOX/fix" WEYLAND_LANG_SCAN_ROOT="$SANDBOX/empty" \
      bash "$SCAN" javascript
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" != *"LANE BROKEN"* ]]
  [[ "$output" == *"eslint"*"rc=1"* ]]
}

@test "the shell's own 'not found' for a missing scanner still fails the lane CLOSED" {
  write_npx_out 127 "sh: 1: eslint: not found"
  run env WEYLAND_LANG_FIXTURE_DIR="$SANDBOX/fix" WEYLAND_LANG_SCAN_ROOT="$SANDBOX/empty" \
      bash "$SCAN" javascript
  [ "$status" -eq 2 ]
  [[ "$output" == *"LANE BROKEN: eslint could not be run"*"eslint: not found"* ]]
}

@test "a scanner the shell cannot run at all (exit 127, a missing vendor/bin path) fails the lane CLOSED (B266)" {
  # Observed (bash 5): a missing vendor/bin/phpstan prints `bash: line 1: vendor/bin/phpstan: No such file or directory`
  # and exits 127, which no message pattern matched: scan_php recorded a missing phpstan as an rc=127 finding.
  write_npx_out 127 "bash: line 1: vendor/bin/phpstan: No such file or directory"
  run env WEYLAND_LANG_FIXTURE_DIR="$SANDBOX/fix" WEYLAND_LANG_SCAN_ROOT="$SANDBOX/empty" \
      bash "$SCAN" javascript
  [ "$status" -eq 2 ]
  [[ "$output" == *"LANE BROKEN: eslint"* ]]
}

@test "a scanner that CRASHED is a broken lane, not a finding count (B266: phpstan's memory limit)" {
  # Observed in dunglas/frankenphp (php.ini memory_limit 128M): phpstan exits 1 and prints this; the lane recorded it
  # as `phpstan rc=1 26 line(s)` of findings.
  write_npx_out 1 "Child process error: PHPStan process crashed because it reached configured PHP memory limit: 128M"
  run env WEYLAND_LANG_FIXTURE_DIR="$SANDBOX/fix" WEYLAND_LANG_SCAN_ROOT="$SANDBOX/empty" \
      bash "$SCAN" javascript
  [ "$status" -eq 2 ]
  [[ "$output" == *"LANE BROKEN: eslint crashed"* ]]
}

# ── B268: dart analyze ran with no dependencies fetched, so every import was "uri_does_not_exist" and the lane counted
#    ~200 lines of resolution errors as findings (rc=3, green). The scan must fetch them first, and fail CLOSED when it
#    cannot. ──
dart_fixture() {
  mkdir -p "$SANDBOX/fix/dart/test"
  printf 'name: fixture\n' > "$SANDBOX/fix/dart/pubspec.yaml"
  : > "$SANDBOX/fix/dart/test/contract_test.dart"
  cat > "$STUB_DIR/dart" <<EOF
#!/usr/bin/env bash
echo "dart \$*" >> "$SANDBOX/dart.log"
case "\$*" in "pub get"*) [ "$1" = ok ] || { echo "Because fixture depends on x, version solving failed."; exit 69; } ;; esac
echo "No issues found!"
EOF
  chmod +x "$STUB_DIR/dart"
}

@test "dart: dependencies are fetched before the analysis (B268)" {
  dart_fixture ok
  run env WEYLAND_LANG_FIXTURE_DIR="$SANDBOX/fix" WEYLAND_LANG_SCAN_ROOT="$SANDBOX/empty" bash "$SCAN" dart
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(sed -n 1p "$SANDBOX/dart.log")" = "dart pub get" ] || { cat "$SANDBOX/dart.log"; return 1; }
  grep -qx 'dart analyze' "$SANDBOX/dart.log" || { cat "$SANDBOX/dart.log"; return 1; }
}

@test "dart: dependencies that do not fetch fail the lane CLOSED, never a finding count (B268)" {
  dart_fixture broken
  run env WEYLAND_LANG_FIXTURE_DIR="$SANDBOX/fix" WEYLAND_LANG_SCAN_ROOT="$SANDBOX/empty" bash "$SCAN" dart
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"LANE BROKEN: dart pub get failed"* ]] || { echo "$output"; return 1; }
  ! grep -qx 'dart analyze' "$SANDBOX/dart.log"
}
