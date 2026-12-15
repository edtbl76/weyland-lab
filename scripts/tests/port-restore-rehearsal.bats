#!/usr/bin/env bats
# scripts/port-restore-rehearsal.sh (B273 / EMA-380, 2026-12-15): copy tofu/port/*.tf to a scratch directory with an
# EMPTY local state, import every resource from live by the id the code names, and the plan must match git. These pin
# its PLUMBING with stubs (tofu, and python3: the bats image has none); the verdicts are import_ids.py's and
# plan_check.py's, whose rules are in scripts/tests/test_port_import_ids.py and test_port_plan_check.py. The real
# runs are recorded in docs/dr.md, row "Port catalog config".

setup() {
  T="$BATS_TEST_TMPDIR"; mkdir -p "$T/bin" "$T/tf"
  SCRIPT="$BATS_TEST_DIRNAME/../port-restore-rehearsal.sh"
  export STUB_DIR="$T" PATH="$T/bin:$PATH"
  export PORT_TF_DIR="$T/tf" PORT_ENV_FILE="$T/port.env" PORT_REHEARSAL_DATA_DIR="$T/data" TMPDIR="$T"
  printf 'export PORT_CLIENT_ID=id\nexport PORT_CLIENT_SECRET=secret\nexport AWS_ACCESS_KEY_ID=admin\n' > "$PORT_ENV_FILE"
  printf 'terraform {}\n' > "$T/tf/main.tf"
  printf 'resource "port_blueprint" "cost" {\n  identifier            = "cost"\n  title                 = "Recurring Cost"\n}\n' \
    > "$T/tf/cost.tf"
  printf '# lock\n' > "$T/tf/.terraform.lock.hcl"
  printf 'SECRET-FILE\n' > "$T/tf/.env"
  export STUB_IDS='port_blueprint.cost cost
port_scorecard.service_s service:s'
  cat > "$T/bin/tofu" <<'SH'
#!/bin/sh
echo "tofu $* | cwd=$PWD | aws=${AWS_ACCESS_KEY_ID:-} | data=${TF_DATA_DIR:-}" >> "$STUB_DIR/calls"
case "$1" in
  init) [ -n "${STUB_INIT_FAILS:-}" ] && { echo "init broke"; exit 1; }
        cp backend_override.tf "$STUB_DIR/seen-override"; ls -A > "$STUB_DIR/seen-files";;
  import) [ "$5" = "${STUB_IMPORT_FAILS:-none}" ] && { echo "Error: Cannot import non-existent remote object"; exit 1; };;
  plan) cp cost.tf "$STUB_DIR/seen-cost"; out=$(echo "$*" | sed -n 's/.*-out=\([^ ]*\).*/\1/p'); : > "$out";;
  show) echo '{"resource_changes": []}';;
esac
exit 0
SH
  cat > "$T/bin/python3" <<'SH'
#!/bin/sh
case "$1" in
  *import_ids.py) [ -n "${STUB_IDS_FAIL:-}" ] && { echo "port_blueprint.x: no identifier attribute" >&2; exit 2; }
                  printf '%s\n' "$STUB_IDS";;
  *plan_check.py) echo "check $3" >> "$STUB_DIR/calls"; printf '%s\n' "${STUB_CHECK_OUT:-MATCH resources=2 reordered=0}"
                  exit "${STUB_CHECK_RC:-0}";;
esac
SH
  chmod +x "$T/bin/tofu" "$T/bin/python3"
}

@test "a matching plan is REHEARSAL OK" {
  run bash "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"REHEARSAL OK MATCH resources=2 reordered=0"* ]]
}

@test "drift is REHEARSAL FAIL with plan_check's lines" {
  STUB_CHECK_OUT='DRIFT port_blueprint.cost update' STUB_CHECK_RC=1 run bash "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"REHEARSAL FAIL"* ]]
  [[ "$output" == *"DRIFT port_blueprint.cost update"* ]]
}

@test "plan_check's NOT A PASS stays NOT A PASS" {
  STUB_CHECK_OUT='NOT A PASS: no resources in the plan' STUB_CHECK_RC=2 run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"* ]]
  [[ "$output" != *"REHEARSAL OK"* ]]
}

@test "the expected count passed to plan_check is the number imported" {
  run bash "$SCRIPT"
  grep -q "^check 2$" "$T/calls"
}

@test "every resource is imported by the id the code names" {
  run bash "$SCRIPT"
  grep -q "^tofu import -input=false -no-color port_blueprint.cost cost " "$T/calls"
  grep -q "^tofu import -input=false -no-color port_scorecard.service_s service:s " "$T/calls"
}

@test "a failed import is NOT A PASS naming the resource" {
  STUB_IMPORT_FAILS='service:s' run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"*"port_scorecard.service_s"* ]]
  [[ "$output" == *"Cannot import non-existent remote object"* ]]
}

@test "no import ids is NOT A PASS" {
  STUB_IDS_FAIL=1 run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"*"no identifier attribute"* ]]
}

@test "a failed init is NOT A PASS with its output" {
  STUB_INIT_FAILS=1 run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"*"init broke"* ]]
}

@test "the state is a local file in the scratch directory, never MinIO" {
  run bash "$SCRIPT"
  grep -q 'backend "local"' "$T/seen-override"
  ! grep -q "aws=admin" "$T/calls"
}

@test "tofu works in a scratch copy, with its data in the reusable cache directory" {
  run bash "$SCRIPT"
  ! grep -q "cwd=$T/tf " "$T/calls"
  grep -q "data=$T/data" "$T/calls"
  grep -qx "cost.tf" "$T/seen-files"
  ! grep -qx ".env" "$T/seen-files"
}

@test "--break changes the cost title in the copy only, before the plan" {
  run bash "$SCRIPT" --break
  grep -q 'Recurring Cost (rehearsal break)' "$T/seen-cost"
  grep -q 'title                 = "Recurring Cost"$' "$T/tf/cost.tf"
}

@test "--break that cannot find the title is NOT A PASS" {
  printf 'resource "port_blueprint" "cost" {\n  identifier = "cost"\n}\n' > "$T/tf/cost.tf"
  run bash "$SCRIPT" --break
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"*"break"* ]]
}

@test "missing Port credentials is NOT A PASS before any tofu call" {
  printf 'export PORT_CLIENT_ID=id\n' > "$PORT_ENV_FILE"
  run bash "$SCRIPT"
  [ "$status" -eq 2 ]
  [[ "$output" == *"NOT A PASS"*"PORT_CLIENT_SECRET"* ]]
  [ ! -e "$T/calls" ]
}

@test "the scratch directory is removed on exit" {
  run bash "$SCRIPT"
  ! ls -d "$T"/tmp.* 2>/dev/null
}

@test "an unknown argument prints usage" {
  run bash "$SCRIPT" --nope
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage"* ]]
}
