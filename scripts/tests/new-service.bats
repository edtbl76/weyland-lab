#!/usr/bin/env bats
#
# new-service.sh — scaffolds a real service FROM a golden path (B153). It makes decisions (validate
# the name/path, rewrite the golden token, drop the lane's selfcheck probe), so it is tested like any
# other decision-making shell. Fail-closed cases assert the REASON, not just a non-zero status.

load helper

setup() {
  NS="$REPO_ROOT/scripts/new-service.sh"
  DEST_ROOT="$(mktemp -d)"
}

teardown() {
  [ -n "${DEST_ROOT:-}" ] && [ -d "$DEST_ROOT" ] && rm -rf "$DEST_ROOT"
  return 0
}

@test "a non-kebab service name is refused with a reason" {
  run bash "$NS" python/fastapi Bad_Name "$DEST_ROOT/x"
  [ "$status" -eq 2 ]
  [[ "$output" == *"kebab-case"* || "$output" == *"lowercase"* ]]
}

@test "a missing golden path is refused with a reason" {
  run bash "$NS" python/does-not-exist svc "$DEST_ROOT/y"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no golden path"* ]]
}

@test "an existing destination is refused (never overwritten)" {
  mkdir -p "$DEST_ROOT/taken"
  run bash "$NS" python/fastapi svc "$DEST_ROOT/taken"
  [ "$status" -eq 2 ]
  [[ "$output" == *"already exists"* ]]
}

@test "scaffolding rewrites the golden token and drops the selfcheck probe" {
  run bash "$NS" python/fastapi billing-api "$DEST_ROOT/billing"
  [ "$status" -eq 0 ]
  [ -f "$DEST_ROOT/billing/main.py" ]
  # SERVICE_NAME rewritten to the new name; no golden- token survives anywhere.
  grep -q 'SERVICE_NAME = "billing-api"' "$DEST_ROOT/billing/main.py"
  ! grep -rq 'golden-python-fastapi' "$DEST_ROOT/billing"
  # the lane's deliberately-failing probe must NOT ship in a real service.
  [ ! -d "$DEST_ROOT/billing/selfcheck" ]
  # a service README replaced the golden-path one.
  grep -q "Scaffolded from" "$DEST_ROOT/billing/README.md"
}

@test "the printed onboarding declaration names the new service" {
  run bash "$NS" node/express orders "$DEST_ROOT/orders"
  [ "$status" -eq 0 ]
  [[ "$output" == *"key: orders"* ]]
  [[ "$output" == *"port_component: orders"* ]]
}

@test "a scaffold owns its copies of the shared code: no sync marker, no 'edit the source' header (B261)" {
  # Golden paths keep synced copies of golden-paths-shared/<lang>/ (scripts/sync-golden-shared.sh). A scaffolded
  # service is outside that sync: the copies become its own, so the marker goes and the header says so.
  run bash "$NS" python/fastapi billing-api "$DEST_ROOT/billing"
  [ "$status" -eq 0 ]
  [ ! -e "$DEST_ROOT/billing/.golden-shared" ]
  [ -f "$DEST_ROOT/billing/items_store.py" ] && [ -f "$DEST_ROOT/billing/integration/test_items_backends.py" ]
  ! grep -rq "edit the source, not this copy" "$DEST_ROOT/billing"
  head -1 "$DEST_ROOT/billing/items_store.py" | grep -q "this service owns it"
}

@test "a Java scaffold owns its // headed copies of the shared JVM module (B263)" {
  run bash "$NS" java/spring-boot billing-svc "$DEST_ROOT/billing"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$DEST_ROOT/billing/.golden-shared" ]
  f="$DEST_ROOT/billing/src/main/java/lab/weyland/golden/shared/ItemStore.java"
  [ -f "$f" ] && [ -f "$DEST_ROOT/billing/src/test/java/lab/weyland/golden/shared/ItemsBackendsIT.java" ]
  ! grep -rq "edit the source, not this copy" "$DEST_ROOT/billing/src"
  head -1 "$f" | grep -q '^// From the weyland golden path shared source golden-paths-shared/java/src/main/java/lab/weyland/golden/shared/ItemStore.java; this service owns it now\.$'
}

@test "a Clojure scaffold owns both shared sources: the ;; headed golden.v2 and the // headed Java module (B263)" {
  run bash "$NS" clojure/ring orders-svc "$DEST_ROOT/orders"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$DEST_ROOT/orders/.golden-shared" ]
  [ ! -e "$DEST_ROOT/orders/src/test/java" ]                     # the ring path skips the JUnit test
  ! grep -rq "edit the source, not this copy" "$DEST_ROOT/orders/src" "$DEST_ROOT/orders/test"
  head -1 "$DEST_ROOT/orders/src/golden/v2.clj" | grep -q '^;; From the weyland golden path shared source golden-paths-shared/clojure/src/golden/v2.clj; this service owns it now\.$'
  head -1 "$DEST_ROOT/orders/src/main/java/lab/weyland/golden/shared/Settings.java" | grep -q '^// From the weyland golden path shared source golden-paths-shared/java/'
}

@test "a Node scaffold owns its // headed copies of the shared code too (B262)" {
  run bash "$NS" node/express orders-api "$DEST_ROOT/orders"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$DEST_ROOT/orders/.golden-shared" ]
  [ -f "$DEST_ROOT/orders/src/shared/items-store.js" ] && [ -f "$DEST_ROOT/orders/integration/items-backends.integration.js" ]
  ! grep -rq "edit the source, not this copy" "$DEST_ROOT/orders" --exclude-dir=node_modules
  head -1 "$DEST_ROOT/orders/src/shared/items-store.js" | grep -q '^// From the weyland golden path shared source golden-paths-shared/node/src/shared/items-store.js; this service owns it now\.$'
}

@test "a Go scaffold owns its // headed copy of the shared Go module, nested go.mod included (B264)" {
  run bash "$NS" go/fiber orders-svc "$DEST_ROOT/orders"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$DEST_ROOT/orders/.golden-shared" ]
  [ -f "$DEST_ROOT/orders/shared/backends.go" ] && [ -f "$DEST_ROOT/orders/integration_test.go" ]
  ! grep -rq "edit the source, not this copy" "$DEST_ROOT/orders"
  head -1 "$DEST_ROOT/orders/shared/go.mod" | grep -q '^// From the weyland golden path shared source golden-paths-shared/go/shared/go.mod; this service owns it now\.$'
  sed -n 2p "$DEST_ROOT/orders/shared/backends.go" | grep -qx '//go:build backends'   # the build constraint survives
  grep -q '^module orders-svc$' "$DEST_ROOT/orders/go.mod"
  grep -q 'const serviceName = "orders-svc"' "$DEST_ROOT/orders/main.go"
}

@test "a Rust scaffold owns its copy of the shared crate: // headed sources, # headed manifest (B265)" {
  run bash "$NS" rust/rocket orders-svc "$DEST_ROOT/orders"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$DEST_ROOT/orders/.golden-shared" ]
  [ -f "$DEST_ROOT/orders/shared/src/backends.rs" ] && [ -f "$DEST_ROOT/orders/src/bin/v2smoke.rs" ]
  ! grep -rq "edit the source, not this copy" "$DEST_ROOT/orders"
  head -1 "$DEST_ROOT/orders/shared/src/lib.rs" | grep -q '^// From the weyland golden path shared source golden-paths-shared/rust/shared/src/lib.rs; this service owns it now\.$'
  head -1 "$DEST_ROOT/orders/shared/Cargo.toml" | grep -q '^# From the weyland golden path shared source golden-paths-shared/rust/shared/Cargo.toml; this service owns it now\.$'
  grep -q '^name = "orders-svc"$' "$DEST_ROOT/orders/Cargo.toml"
  grep -q 'const SERVICE_NAME: &str = "orders-svc";' "$DEST_ROOT/orders/src/main.rs"
}

@test "scaffolding leaves dependency directories behind: Composer's vendor/ like node_modules (B266)" {
  # A golden path used locally has a vendor/ (git-ignored); a scaffold copied it, hundreds of files of dependencies.
  local v="$REPO_ROOT/golden-paths/php/slim/vendor" made=0
  [ -d "$v" ] || { mkdir -p "$v"; made=1; }
  : > "$v/bats-marker"
  run bash "$NS" php/slim orders-php "$DEST_ROOT/op"
  rm -f "$v/bats-marker"; [ "$made" = 1 ] && rmdir "$v"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -f "$DEST_ROOT/op/src/App.php" ]
  [ ! -e "$DEST_ROOT/op/vendor" ]
}

@test "scaffolding leaves the BEAM's build output behind: Mix/rebar3 _build/ and Mix deps/ (B267)" {
  local d="$REPO_ROOT/golden-paths/elixir/plug" made=""
  for sub in _build deps; do [ -d "$d/$sub" ] || { mkdir -p "$d/$sub"; made="$made $sub"; }; : > "$d/$sub/bats-marker"; done
  run bash "$NS" elixir/plug orders-ex "$DEST_ROOT/ox"
  for sub in _build deps; do rm -f "$d/$sub/bats-marker"; done
  for sub in $made; do rmdir "$d/$sub"; done
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -f "$DEST_ROOT/ox/lib/golden_plug/router.ex" ]
  [ ! -e "$DEST_ROOT/ox/_build" ] && [ ! -e "$DEST_ROOT/ox/deps" ]
}

@test "a scaffold owns its JSON copies of the shared code too: the _generated marker is rewritten (B270)" {
  # A JSON copy carries the sync marker as its first key, on line 2 (scripts/sync-golden-shared.sh), not as a line-1
  # comment; B269's frontend scaffolds kept "edit the source, not this copy" in contract/items.json.
  run bash "$NS" frontend/vue shop-ui "$DEST_ROOT/shop"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -f "$DEST_ROOT/shop/contract/items.json" ]
  ! grep -rq "edit the source, not this copy" "$DEST_ROOT/shop" || { grep -rl "edit the source, not this copy" "$DEST_ROOT/shop"; return 1; }
  sed -n 2p "$DEST_ROOT/shop/contract/items.json" \
    | grep -q '^  "_generated": "From the weyland golden path shared source golden-paths-shared/frontend/contract/items.json; this service owns it now.",$'
}

@test "a golden-path directory with no Dockerfile that is not a mobile client is still refused, with the reason (B270)" {
  run bash "$NS" frontend nothing-here "$DEST_ROOT/x"
  [ "$status" -eq 2 ]
  [[ "$output" == *"not a scaffoldable golden path"* ]] || { echo "$output"; return 1; }
  [ ! -e "$DEST_ROOT/x" ]
}

@test "each mobile client scaffolds: its golden-<framework> token rewritten, a client README, no service onboarding (B270)" {
  local fw
  for fw in flutter react-native swift-tokamak swift-ios; do
    run bash "$NS" "mobile/$fw" field-app "$DEST_ROOT/$fw"
    [ "$status" -eq 0 ] || { echo "$fw: $output"; return 1; }
    ! grep -rIq "golden-$fw" "$DEST_ROOT/$fw" || { echo "$fw: token survived in $(grep -rIl "golden-$fw" "$DEST_ROOT/$fw")"; return 1; }
    grep -q "Scaffolded from the \`mobile/$fw\` golden path" "$DEST_ROOT/$fw/README.md" || { echo "$fw: README"; return 1; }
    grep -q "CLIENT" "$DEST_ROOT/$fw/README.md" || { echo "$fw: README is not a client's"; return 1; }
    ! grep -q "/health\|registry.weyland.lab" "$DEST_ROOT/$fw/README.md" || { echo "$fw: README claims a service"; return 1; }
    [[ "$output" != *"applications.yaml"* ]] || { echo "$fw: printed a service onboarding block"; return 1; }
    [[ "$output" == *"client"* ]] || { echo "$fw: $output"; return 1; }
    ! grep -rq "edit the source, not this copy" "$DEST_ROOT/$fw" || { echo "$fw: kept a sync marker"; return 1; }
  done
}

@test "a mobile scaffold leaves the toolchains' build output behind: SwiftPM .build, carton Bundle, .dart_tool (B270)" {
  local gp="$REPO_ROOT/golden-paths/mobile"
  mkdir -p "$gp/swift-tokamak/.build/probe" "$gp/swift-tokamak/Bundle/probe" "$gp/flutter/.dart_tool/probe"
  run bash "$NS" mobile/swift-tokamak field-web "$DEST_ROOT/tok"
  local tok_status=$status
  run bash "$NS" mobile/flutter field-app "$DEST_ROOT/fl"
  local fl_status=$status
  rmdir "$gp/swift-tokamak/.build/probe" "$gp/swift-tokamak/Bundle/probe" "$gp/flutter/.dart_tool/probe"
  rmdir "$gp/swift-tokamak/Bundle" 2>/dev/null || true
  # one assertion per line: bats does not fail a test on a non-final command of an && list
  [ "$tok_status" -eq 0 ]
  [ "$fl_status" -eq 0 ]
  [ -f "$DEST_ROOT/tok/Package.swift" ]
  [ ! -e "$DEST_ROOT/tok/.build" ]
  [ ! -e "$DEST_ROOT/tok/Bundle" ]
  [ ! -e "$DEST_ROOT/fl/.dart_tool" ]
}
