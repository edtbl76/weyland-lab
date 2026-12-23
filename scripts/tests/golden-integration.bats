#!/usr/bin/env bats
# scripts/ci/golden-integration.sh — the golden paths' integration tier runner (B260). It runs each path's integration/
# tests against REAL backends (CI sidecars). These pin its decisions: an unknown ecosystem, a backend that never answers
# and a run with nothing to test are each exit 2 (never a pass), and a failing path is exit 1 with its name.

setup() {
  RUNNER="$BATS_TEST_DIRNAME/../ci/golden-integration.sh"
  SANDBOX="$(mktemp -d)"; STUB_LOG="$SANDBOX/stub.log"; mkdir -p "$SANDBOX/bin"; : > "$STUB_LOG"
  export PATH="$SANDBOX/bin:$PATH" STUB_LOG
  mkdir -p "$SANDBOX/golden-paths/python/fw/integration"
  : > "$SANDBOX/golden-paths/python/fw/integration/test_backends.py"
  : > "$SANDBOX/golden-paths/python/fw/requirements-integration.txt"
  # The stand-in backend binds port 0 (the OS picks a free one) and writes the port it got. A random port from
  # 20000-39999 overlapped Linux's ephemeral range (32768-60999): when an outgoing connection held it, the server could
  # not bind, nothing answered, and an unrelated test failed "backend unreachable" (CI #771, and the earlier flakes).
  python3 -c 'import http.server, sys
s = http.server.HTTPServer(("127.0.0.1", 0), http.server.SimpleHTTPRequestHandler)
open(sys.argv[1], "w").write(str(s.server_port)); s.serve_forever()' "$SANDBOX/port" >/dev/null 2>&1 &
  LISTENER=$!
  local up=0
  for _ in $(seq 1 300); do
    PORT="$(cat "$SANDBOX/port" 2>/dev/null || true)"   # not written yet: keep waiting (bats runs setup under set -e)
    [ -n "$PORT" ] && (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null && { up=1; break; }
    sleep 0.1
  done
  [ "$up" -eq 1 ] || { echo "setup: the stand-in backend never answered (port '${PORT:-}')" >&2; return 1; }
  export GOLDEN_DATABASE_URL="postgresql://u:p@127.0.0.1:$PORT/db" GOLDEN_VALKEY_URL="redis://127.0.0.1:$PORT/0"
  export GOLDEN_KAFKA_BOOTSTRAP="127.0.0.1:$PORT" GOLDEN_S3_ENDPOINT="http://127.0.0.1:$PORT"
  export GOLDEN_PATHS_ROOT="$SANDBOX/golden-paths" INTEGRATION_WAIT_S=10 LANG_JUNIT_DIR="$SANDBOX/junit"
}

teardown() {
  kill "$LISTENER" 2>/dev/null || true
  rm -rf "$SANDBOX"
}

stub() { # stub <cmd> <exit> <output>
  printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\necho "%s"\nexit %s\n' "$1" "$STUB_LOG" "$3" "$2" > "$SANDBOX/bin/$1"
  chmod +x "$SANDBOX/bin/$1"
}

@test "an unknown ecosystem is exit 2, named" {
  run bash "$RUNNER" cobol
  [ "$status" -eq 2 ]
  [[ "$output" == *"cobol"* ]]
}

@test "no path with integration tests is exit 2: verifying nothing is not a pass" {
  rm -rf "$SANDBOX/golden-paths/python/fw/integration"
  stub pip 0 ok; stub pytest 0 "1 passed"
  run bash "$RUNNER" python
  [ "$status" -eq 2 ]
  [[ "$output" == *"no integration tests"* ]]
}

@test "a backend that never answers is exit 2 and named, before any test runs" {
  export GOLDEN_VALKEY_URL="redis://127.0.0.1:1/0"
  stub pip 0 ok; stub pytest 0 "1 passed"
  run bash "$RUNNER" python
  [ "$status" -eq 2 ]
  [[ "$output" == *"valkey"* && "$output" == *"unreachable"* ]]
  ! grep -q '^pytest' "$STUB_LOG"
}

@test "each path's integration tests run with its clients installed and a JUnit report" {
  stub pip 0 ok; stub pytest 0 "5 passed"
  run bash "$RUNNER" python
  [ "$status" -eq 0 ]
  grep -qE '^pip .*requirements-integration\.txt' "$STUB_LOG"
  # trunk-upload.sh reads only <dir>/<source>/*.xml (CI #740: a top-level file was "no JUnit reports")
  grep -qE "^pytest .*integration .*--junitxml=$SANDBOX/junit/integration-python/python-fw\.xml" "$STUB_LOG"
  [ -d "$SANDBOX/junit/integration-python" ]
}

@test "a failing path is exit 1 and named" {
  stub pip 0 ok; stub pytest 1 "1 failed"
  run bash "$RUNNER" python
  [ "$status" -eq 1 ]
  [[ "$output" == *"python/fw"* && "$output" == *"FAILED"* ]]
}

@test "REGRESSION (CI #739): a relative LANG_JUNIT_DIR resolves from where the runner starts, not inside a path" {
  # CI passes reports/junit; the runner resolved it after cd-ing into the golden path, found nothing, and the
  # report landed outside the workspace, so trunk-upload had nothing to upload.
  stub pip 0 ok; stub pytest 0 "5 passed"
  cd "$SANDBOX"
  LANG_JUNIT_DIR=reports/junit run bash "$RUNNER" python
  [ "$status" -eq 0 ]
  [ -d "$SANDBOX/reports/junit" ]
  grep -qE "^pytest .*--junitxml=$SANDBOX/reports/junit/integration-python/python-fw\.xml" "$STUB_LOG"
}

# ── node (B262) ─────────────────────────────────────────────────────────────────────────────────────────────────────
node_path() { # node_path <name> [package.json] — a node golden path with integration tests
  mkdir -p "$SANDBOX/golden-paths/node/$1/integration"
  : > "$SANDBOX/golden-paths/node/$1/integration/items-backends.integration.js"
  printf '%s\n' "${2:-{\"scripts\": {\"test\": \"jest\"}}}" > "$SANDBOX/golden-paths/node/$1/package.json"
}

@test "node: each path installs from its lockfile and runs its *.integration.js with node --test and a JUnit report" {
  node_path fw
  stub npm 0 ok; stub node 0 "# pass 5"
  run bash "$RUNNER" node
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^npm ci' "$STUB_LOG"
  ! grep -qE '^npm run (--silent )?build' "$STUB_LOG"                  # no build script: nothing to build
  grep -qE "^node --test .*--test-reporter=junit --test-reporter-destination=$SANDBOX/junit/integration-node/node-fw\.xml .*integration/items-backends\.integration\.js" "$STUB_LOG"
  [[ "$output" == *"node OK (1 path(s))"* ]]
}

@test "node: a path with a build script (TypeScript: its tests load dist/) is built before its tests run" {
  node_path nest '{"scripts": {"build": "tsc -p tsconfig.build.json", "test": "jest"}}'
  stub npm 0 ok; stub node 0 "# pass 5"
  run bash "$RUNNER" node
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(grep -nE '^npm run (--silent )?build' "$STUB_LOG" | cut -d: -f1)" -lt "$(grep -nE '^node --test' "$STUB_LOG" | cut -d: -f1)" ]
}

@test "node: a failing install or test is exit 1 and names the path" {
  node_path fw
  stub npm 1 "npm ERR! lockfile"; stub node 0 "# pass 5"
  run bash "$RUNNER" node
  [ "$status" -eq 1 ]
  [[ "$output" == *"node/fw (client install)"* ]]
  stub npm 0 ok; stub node 1 "# fail 1"
  run bash "$RUNNER" node
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAILED: node/fw"* ]]
}

@test "node: no path with *.integration.js is exit 2: verifying nothing is not a pass" {
  mkdir -p "$SANDBOX/golden-paths/node/fw"
  stub npm 0 ok; stub node 0 "# pass 5"
  run bash "$RUNNER" node
  [ "$status" -eq 2 ]
  [[ "$output" == *"no integration tests found for node"* ]]
}

@test "REGRESSION (pipeline #592 class): node's bare <testcase> report is wrapped in a <testsuite>, or Trunk counts 0" {
  node_path fw
  stub npm 0 ok
  # a node stub that writes what node's junit reporter writes for top-level test() calls: cases straight under
  # <testsuites> (observed 2026-11-27, integration-node run against real backends)
  cat > "$SANDBOX/bin/node" <<'EOF'
#!/usr/bin/env bash
echo "node $*" >> "$STUB_LOG"
dest=""; for a in "$@"; do case "$a" in --test-reporter-destination=stdout) ;; --test-reporter-destination=*) dest="${a#*=}" ;; esac; done
printf '<?xml version="1.0" encoding="utf-8"?>\n<testsuites>\n\t<testcase name="t" time="0.1" classname="test"/>\n</testsuites>\n' > "$dest"
EOF
  chmod +x "$SANDBOX/bin/node"
  run bash "$RUNNER" node
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q '<testsuite name="node-fw">' "$SANDBOX/junit/integration-node/node-fw.xml"
  grep -q '</testsuite>' "$SANDBOX/junit/integration-node/node-fw.xml"
}

# ── jvm (B263) ──────────────────────────────────────────────────────────────────────────────────────────────────────
jvm_path() { # jvm_path <lang>/<name> — a Maven golden path with an integration profile and *IT tests
  mkdir -p "$SANDBOX/golden-paths/$1/src/test/java/x"
  : > "$SANDBOX/golden-paths/$1/src/test/java/x/ItemsBackendsIT.java"
  printf '<project><profiles><profile><id>integration</id></profile></profiles></project>\n' > "$SANDBOX/golden-paths/$1/pom.xml"
}

mvn_stub() { # mvn_stub <exit> — logs its args and writes one Failsafe report, as a real `mvn verify -Pintegration` does
  cat > "$SANDBOX/bin/mvn" <<EOF
#!/usr/bin/env bash
echo "mvn \$*" >> "$STUB_LOG"
mkdir -p target/failsafe-reports
printf '<testsuite name="x.ItemsBackendsIT" tests="5"><testcase name="t"/></testsuite>\n' > target/failsafe-reports/TEST-x.ItemsBackendsIT.xml
exit $1
EOF
  chmod +x "$SANDBOX/bin/mvn"
}

@test "jvm: each Maven path runs its integration profile, and its Failsafe reports land per source for Trunk" {
  jvm_path java/fw
  mvn_stub 0
  run bash "$RUNNER" jvm
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^mvn .*-Pintegration.* verify|^mvn .*verify.*-Pintegration' "$STUB_LOG"
  [ -f "$SANDBOX/junit/integration-jvm/java-fw-TEST-x.ItemsBackendsIT.xml" ]
  [[ "$output" == *"jvm OK (1 path(s))"* ]]
}

@test "jvm: a failing path is exit 1 and named, and its reports are still collected" {
  jvm_path java/fw
  mvn_stub 1
  run bash "$RUNNER" jvm
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAILED: java/fw"* ]]
  [ -f "$SANDBOX/junit/integration-jvm/java-fw-TEST-x.ItemsBackendsIT.xml" ]
}

@test "jvm: a path that ran but wrote no Failsafe report is a failure, never a pass" {
  jvm_path java/fw
  printf '#!/usr/bin/env bash\necho "mvn $*" >> "%s"\nexit 0\n' "$STUB_LOG" > "$SANDBOX/bin/mvn"; chmod +x "$SANDBOX/bin/mvn"
  run bash "$RUNNER" jvm
  [ "$status" -eq 1 ]
  [[ "$output" == *"java/fw (no integration report)"* ]]
}

@test "jvm: no path with *IT tests is exit 2: verifying nothing is not a pass" {
  mkdir -p "$SANDBOX/golden-paths/java/fw"
  mvn_stub 0
  run bash "$RUNNER" jvm
  [ "$status" -eq 2 ]
  [[ "$output" == *"no integration tests found for jvm"* ]]
}

# ── kotlin, scala, clojure (B263 batch 2): the shared Java module, each in its own build tool ───────────────────────
tool_stub() { # tool_stub <cmd> <exit> <report-dir> <report-name> — logs its args, writes one JUnit report where the tool does
  cat > "$SANDBOX/bin/$1" <<EOF
#!/usr/bin/env bash
echo "$1 \$*" >> "$STUB_LOG"
mkdir -p "$3"
printf '<testsuite name="x" tests="5"><testcase name="t"/></testsuite>\n' > "$3/$4"
exit $2
EOF
  chmod +x "$SANDBOX/bin/$1"
}

@test "kotlin: gradle runs the integrationTest task and its reports land per source" {
  mkdir -p "$SANDBOX/golden-paths/kotlin/ktor/src/test/java/x"; : > "$SANDBOX/golden-paths/kotlin/ktor/src/test/java/x/ItemsBackendsIT.java"
  : > "$SANDBOX/golden-paths/kotlin/ktor/build.gradle.kts"
  tool_stub gradle 0 build/test-results/integrationTest TEST-x.ItemsBackendsIT.xml
  run bash "$RUNNER" kotlin
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^gradle .*integrationTest' "$STUB_LOG"
  [ -f "$SANDBOX/junit/integration-kotlin/kotlin-ktor-TEST-x.ItemsBackendsIT.xml" ]
}

@test "scala: sbt runs the *IT suites (-Dintegration=true) and its reports land per source" {
  mkdir -p "$SANDBOX/golden-paths/scala/http4s/src/test/scala"; : > "$SANDBOX/golden-paths/scala/http4s/src/test/scala/ItemsBackendsIT.scala"
  : > "$SANDBOX/golden-paths/scala/http4s/build.sbt"
  tool_stub sbt 0 target/test-reports TEST-golden.ItemsBackendsIT.xml
  run bash "$RUNNER" scala
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^sbt .*-Dintegration=true.* test' "$STUB_LOG"
  [ -f "$SANDBOX/junit/integration-scala/scala-http4s-TEST-golden.ItemsBackendsIT.xml" ]
}

@test "clojure: lein runs the integration profile through test2junit and its reports land per source" {
  mkdir -p "$SANDBOX/golden-paths/clojure/ring/test/golden"; : > "$SANDBOX/golden-paths/clojure/ring/test/golden/items_backends_it_test.clj"
  : > "$SANDBOX/golden-paths/clojure/ring/project.clj"
  tool_stub lein 0 test2junit/xml golden.items-backends-it-test.xml
  run bash "$RUNNER" clojure
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^lein with-profile \+integration test2junit' "$STUB_LOG"
  [ -f "$SANDBOX/junit/integration-clojure/clojure-ring-golden.items-backends-it-test.xml" ]
}

@test "kotlin/scala/clojure: a path that ran but wrote no report is a failure, never a pass" {
  mkdir -p "$SANDBOX/golden-paths/scala/http4s/src/test/scala"; : > "$SANDBOX/golden-paths/scala/http4s/src/test/scala/ApiPostgresIT.scala"
  : > "$SANDBOX/golden-paths/scala/http4s/build.sbt"
  printf '#!/usr/bin/env bash\necho "sbt $*" >> "%s"\nexit 0\n' "$STUB_LOG" > "$SANDBOX/bin/sbt"; chmod +x "$SANDBOX/bin/sbt"
  run bash "$RUNNER" scala
  [ "$status" -eq 1 ]
  [[ "$output" == *"scala/http4s (no integration report)"* ]]
}

gotestsum_stub() { # gotestsum_stub <exit> <testcases> — logs its args and writes the --junitfile report, as gotestsum does
  cat > "$SANDBOX/bin/gotestsum" <<EOF
#!/usr/bin/env bash
echo "gotestsum \$*" >> "$STUB_LOG"
out=""; prev=""
for a in "\$@"; do [ "\$prev" = --junitfile ] && out="\$a"; prev="\$a"; done
cases=""; for i in \$(seq 1 $2); do cases="\$cases<testcase classname=\"golden-go-gin\" name=\"TestIntegration\$i\"></testcase>"; done
printf '<testsuites><testsuite name="golden-go-gin" tests="%s">%s</testsuite></testsuites>\n' "$2" "\$cases" > "\$out"
exit $1
EOF
  chmod +x "$SANDBOX/bin/gotestsum"
}

go_path() { # go_path <fw>: a Go golden path with a backends-tagged integration test
  mkdir -p "$SANDBOX/golden-paths/go/$1"; : > "$SANDBOX/golden-paths/go/$1/go.mod"
  printf '//go:build backends\n\npackage main\n' > "$SANDBOX/golden-paths/go/$1/integration_test.go"
}

@test "go: each path runs its backends-tagged tests and the shared module's through gotestsum, with a JUnit report (B264)" {
  go_path gin; stub go 0 ok; gotestsum_stub 0 3
  run bash "$RUNNER" go
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^go mod download' "$STUB_LOG"
  grep -qE '^gotestsum .*-- -tags backends -run Integration -count=1 \. weyland\.lab/golden/shared$' "$STUB_LOG"
  [ -f "$SANDBOX/junit/integration-go/go-gin.xml" ]
}

@test "go: a failing path is exit 1 and named (B264)" {
  go_path gin; go_path echo; stub go 0 ok; gotestsum_stub 1 2
  run bash "$RUNNER" go
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAILED: go/echo go/gin"* ]]
}

@test "go: a run whose report holds no test case verified nothing: a failure, never a pass (B264)" {
  # `go test -run Integration` with nothing matching exits 0 ("no tests to run"): the report is the evidence.
  go_path gin; stub go 0 ok; gotestsum_stub 0 0
  run bash "$RUNNER" go
  [ "$status" -eq 1 ]
  [[ "$output" == *"go/gin (no integration report)"* ]]
}

@test "go: no path with a backends-tagged test is exit 2: verifying nothing is not a pass (B264)" {
  mkdir -p "$SANDBOX/golden-paths/go/gin"; printf 'package main\n' > "$SANDBOX/golden-paths/go/gin/main_test.go"
  stub go 0 ok; gotestsum_stub 0 3
  run bash "$RUNNER" go
  [ "$status" -eq 2 ]
  [[ "$output" == *"no integration tests found for go"* ]]   # the reason, not just the status (an unknown ecosystem is 2 too)
}

cargo_stub() { # cargo_stub <exit> <testcases> — logs its args; `cargo nextest run` writes the JUnit its config names
  cat > "$SANDBOX/bin/cargo" <<EOF
#!/usr/bin/env bash
echo "cargo \$*" >> "$STUB_LOG"
[ "\$1" = nextest ] || exit 0
cfg=""; prev=""
for a in "\$@"; do [ "\$prev" = --config-file ] && cfg="\$a"; prev="\$a"; done
out=\$(sed -n 's/^path = "\(.*\)"$/\1/p' "\$cfg")
cases=""; for i in \$(seq 1 $2); do cases="\$cases<testcase classname=\"golden-rust-axum\" name=\"integration::t\$i\"></testcase>"; done
printf '<testsuites><testsuite name="golden-rust-axum" tests="%s">%s</testsuite></testsuites>\n' "$2" "\$cases" > "\$out"
exit $1
EOF
  chmod +x "$SANDBOX/bin/cargo"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$SANDBOX/bin/cargo-nextest"; chmod +x "$SANDBOX/bin/cargo-nextest"
}

rust_path() { # rust_path <fw>: a Rust golden path that invokes the shared integration tests
  mkdir -p "$SANDBOX/golden-paths/rust/$1/src"; : > "$SANDBOX/golden-paths/rust/$1/Cargo.toml"
  printf '#[cfg(feature = "backends")]\ngolden_shared::integration_tests!(#[tokio::test] test_app);\n' > "$SANDBOX/golden-paths/rust/$1/src/main.rs"
}

@test "rust: each path runs its integration tests with the backends feature through nextest, with a JUnit report (B265)" {
  rust_path axum; cargo_stub 0 7
  run bash "$RUNNER" rust
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^cargo fetch --locked' "$STUB_LOG"
  grep -qE "^cargo nextest run --workspace --locked --features backends --config-file .* -E test\(integration\)$" "$STUB_LOG"
  [ -f "$SANDBOX/junit/integration-rust/rust-axum.xml" ]
}

@test "rust: a run whose report holds no test case verified nothing: a failure, never a pass (B265)" {
  rust_path axum; cargo_stub 0 0
  run bash "$RUNNER" rust
  [ "$status" -eq 1 ]
  [[ "$output" == *"rust/axum (no integration report)"* ]]
}

@test "rust: no path that invokes the integration tests is exit 2: verifying nothing is not a pass (B265)" {
  mkdir -p "$SANDBOX/golden-paths/rust/axum/src"; printf 'fn main() {}\n' > "$SANDBOX/golden-paths/rust/axum/src/main.rs"
  cargo_stub 0 7
  run bash "$RUNNER" rust
  [ "$status" -eq 2 ]
  [[ "$output" == *"no integration tests found for rust"* ]]
}

dotnet_stub() { # dotnet_stub <exit> <testcases> — logs its args; `dotnet test --logger junit;LogFilePath=X` writes X
  cat > "$SANDBOX/bin/dotnet" <<EOF
#!/usr/bin/env bash
echo "dotnet \$*" >> "$STUB_LOG"
[ "\$1" = test ] || exit 0
out=""
for a in "\$@"; do case "\$a" in junit\;LogFilePath=*) out="\${a#junit;LogFilePath=}" ;; esac; done
cases=""; for i in \$(seq 1 $2); do cases="\$cases<testcase classname=\"BackendsTests\" name=\"t\$i\"></testcase>"; done
printf '<testsuites><testsuite name="IntegrationTests" tests="%s">%s</testsuite></testsuites>\n' "$2" "\$cases" > "\$out"
exit $1
EOF
  chmod +x "$SANDBOX/bin/dotnet"
  mkdir -p "$SANDBOX/junit-logger"; export JUNIT_LOGGER_DIR="$SANDBOX/junit-logger"
}

dotnet_path() { # dotnet_path <fw>: a .NET golden path with an IntegrationTests project
  mkdir -p "$SANDBOX/golden-paths/dotnet/$1/IntegrationTests"; : > "$SANDBOX/golden-paths/dotnet/$1/IntegrationTests/IntegrationTests.csproj"
}

@test "dotnet: each path runs its IntegrationTests project with the JUnit logger (B266)" {
  dotnet_path aspnet; dotnet_stub 0 7
  run bash "$RUNNER" dotnet
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE "^dotnet test IntegrationTests/IntegrationTests.csproj --nologo --test-adapter-path .*junit-logger --logger junit;LogFilePath=.*dotnet-aspnet.xml$" "$STUB_LOG"
  [ -f "$SANDBOX/junit/integration-dotnet/dotnet-aspnet.xml" ]
}

@test "dotnet: no JUnit logger is no report: a failure, never a pass (B266)" {
  dotnet_path aspnet; dotnet_stub 0 7; unset JUNIT_LOGGER_DIR
  run bash "$RUNNER" dotnet
  [ "$status" -eq 1 ]
  [[ "$output" == *"dotnet/aspnet (no integration report)"* ]]
}

@test "dotnet: a run whose report holds no test case verified nothing (B266)" {
  dotnet_path aspnet; dotnet_stub 0 0
  run bash "$RUNNER" dotnet
  [ "$status" -eq 1 ]
  [[ "$output" == *"dotnet/aspnet (no integration report)"* ]]
}

@test "dotnet: no path with an IntegrationTests project is exit 2: verifying nothing is not a pass (B266)" {
  mkdir -p "$SANDBOX/golden-paths/dotnet/aspnet"; dotnet_stub 0 7
  run bash "$RUNNER" dotnet
  [ "$status" -eq 2 ]
  [[ "$output" == *"no integration tests found for dotnet"* ]]
}

bundle_stub() { # bundle_stub <install-exit> <test-exit> <testcases> — logs; `bundle exec rake` writes a report into WEYLAND_JUNIT_DIR
  cat > "$SANDBOX/bin/bundle" <<EOF
#!/usr/bin/env bash
echo "bundle \$* BUNDLE_WITH=\${BUNDLE_WITH:-} GEMFILE=\$(basename "\${BUNDLE_GEMFILE:-}")" >> "$STUB_LOG"
[ "\$1" = install ] && exit $1
cases=""; for i in \$(seq 1 $3); do cases="\$cases<testcase classname=\"ItemsBackendsTest\" name=\"t\$i\"/>"; done
mkdir -p "\$WEYLAND_JUNIT_DIR"
printf '<testsuites><testsuite name="ItemsBackendsTest" tests="%s">%s</testsuite></testsuites>\n' "$3" "\$cases" > "\$WEYLAND_JUNIT_DIR/TEST-ItemsBackendsTest.xml"
exit $2
EOF
  chmod +x "$SANDBOX/bin/bundle"
  export RUBY_JUNIT_REPORTERS_VERSION=1.8.0
}

ruby_path() { # ruby_path <fw>: a Ruby golden path with an integration/ test
  mkdir -p "$SANDBOX/golden-paths/ruby/$1/integration"; : > "$SANDBOX/golden-paths/ruby/$1/Gemfile"; : > "$SANDBOX/golden-paths/ruby/$1/Gemfile.lock"
  : > "$SANDBOX/golden-paths/ruby/$1/integration/items_backends_test.rb"
}

@test "ruby: each path installs the integration group and runs rake test:integration with the JUnit reporter (B266)" {
  ruby_path sinatra; bundle_stub 0 0 7
  run bash "$RUNNER" ruby
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^bundle install --quiet BUNDLE_WITH=integration GEMFILE=.*\.Gemfile$' "$STUB_LOG"
  grep -qE '^bundle exec rake test:integration BUNDLE_WITH=integration GEMFILE=.*\.Gemfile$' "$STUB_LOG"
  [ -f "$SANDBOX/junit/integration-ruby/ruby-sinatra-TEST-ItemsBackendsTest.xml" ]
}

@test "ruby: a failed install is named as the client install (B266)" {
  ruby_path sinatra; bundle_stub 1 0 7
  run bash "$RUNNER" ruby
  [ "$status" -eq 1 ]
  [[ "$output" == *"ruby/sinatra (client install)"* ]]
}

@test "ruby: no reporter version, or a report with no test case, verified nothing (B266)" {
  ruby_path sinatra; bundle_stub 0 0 0
  run bash "$RUNNER" ruby
  [ "$status" -eq 1 ] && [[ "$output" == *"ruby/sinatra (no integration report)"* ]]
  bundle_stub 0 0 7; unset RUBY_JUNIT_REPORTERS_VERSION
  run bash "$RUNNER" ruby
  [ "$status" -eq 1 ] && [[ "$output" == *"ruby/sinatra (no integration report)"* ]]
}

@test "ruby: no path with integration tests is exit 2: verifying nothing is not a pass (B266)" {
  mkdir -p "$SANDBOX/golden-paths/ruby/sinatra"; bundle_stub 0 0 7
  run bash "$RUNNER" ruby
  [ "$status" -eq 2 ]
  [[ "$output" == *"no integration tests found for ruby"* ]]
}

php_path() { # php_path <fw> <phpunit-exit> <testcases>: a PHP golden path whose vendor/bin/phpunit writes a JUnit report
  local d="$SANDBOX/golden-paths/php/$1"
  mkdir -p "$d/integration" "$d/vendor/bin"; : > "$d/composer.json"; : > "$d/phpunit-integration.xml"
  : > "$d/integration/ItemsBackendsTest.php"
  cat > "$d/vendor/bin/phpunit" <<EOF
#!/usr/bin/env bash
echo "phpunit \$*" >> "$STUB_LOG"
report=""; while [ \$# -gt 0 ]; do [ "\$1" = --log-junit ] && report="\$2"; shift; done
cases=""; for i in \$(seq 1 $3); do cases="\$cases<testcase class=\"ItemsBackendsTest\" name=\"t\$i\"/>"; done
printf '<testsuites><testsuite name="integration" tests="%s">%s</testsuite></testsuites>\n' "$3" "\$cases" > "\$report"
exit $2
EOF
  chmod +x "$d/vendor/bin/phpunit"
}

php_ext_stub() { # php_ext_stub <exit>: `php -r` answers whether pdo_pgsql and rdkafka are loaded
  stub php "$1" ""
}

@test "php: each path installs its locked clients and runs the integration suite with a JUnit report (B266)" {
  php_path slim 0 7; php_ext_stub 0; stub composer 0 ok
  run bash "$RUNNER" php
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^composer install --no-interaction --no-progress' "$STUB_LOG"
  grep -qE '^phpunit -c phpunit-integration.xml --log-junit .*/integration-php/php-slim\.xml$' "$STUB_LOG"
  grep -q '<testcase' "$SANDBOX/junit/integration-php/php-slim.xml"
}

@test "php: a missing pdo_pgsql or rdkafka extension is named as the client install, before any test runs (B266)" {
  php_path slim 0 7; php_ext_stub 1; stub composer 0 ok
  run bash "$RUNNER" php
  [ "$status" -eq 1 ]
  [[ "$output" == *"pdo_pgsql and rdkafka"* && "$output" == *"php/slim (client install)"* ]]
  ! grep -q '^phpunit' "$STUB_LOG"
}

@test "php: a failed composer install is named as the client install (B266)" {
  php_path slim 0 7; php_ext_stub 0; stub composer 1 "Your lock file does not contain a compatible set of packages"
  run bash "$RUNNER" php
  [ "$status" -eq 1 ]
  [[ "$output" == *"php/slim (client install)"* ]]
  ! grep -q '^phpunit' "$STUB_LOG"
}

@test "php: a failing suite is named, and a report with no test case verified nothing (B266)" {
  php_path slim 1 7; php_ext_stub 0; stub composer 0 ok
  run bash "$RUNNER" php
  [ "$status" -eq 1 ] && [[ "$output" == *"FAILED: php/slim"* ]]
  php_path slim 0 0
  run bash "$RUNNER" php
  [ "$status" -eq 1 ] && [[ "$output" == *"php/slim (no integration report)"* ]]
}

@test "php: no path with integration tests is exit 2: verifying nothing is not a pass (B266)" {
  mkdir -p "$SANDBOX/golden-paths/php/slim"; php_ext_stub 0; stub composer 0 ok
  run bash "$RUNNER" php
  [ "$status" -eq 2 ]
  [[ "$output" == *"no integration tests found for php"* ]]
}

mix_stub() { # mix_stub <deps-exit> <test-exit> <testcases>: `mix test` writes junit_formatter's report under _build/integration
  cat > "$SANDBOX/bin/mix" <<EOF
#!/usr/bin/env bash
echo "mix \$* MIX_ENV=\${MIX_ENV:-}" >> "$STUB_LOG"
[ "\$1" = deps.get ] && exit $1
if [ "\$1" = test ]; then
  cases=""; for i in \$(seq 1 $3); do cases="\$cases<testcase classname=\"Golden.ItemsBackendsTest\" name=\"t\$i\"/>"; done
  mkdir -p _build/integration/lib/golden_plug
  printf '<testsuites><testsuite name="x" tests="%s">%s</testsuite></testsuites>\n' "$3" "\$cases" > _build/integration/lib/golden_plug/test-junit-report.xml
  exit $2
fi
exit 0
EOF
  chmod +x "$SANDBOX/bin/mix"
}

rebar3_stub() { # rebar3_stub <compile-exit> <eunit-exit> <testcases>: eunit writes surefire reports where REBAR_CONFIG says
  cat > "$SANDBOX/bin/rebar3" <<EOF
#!/usr/bin/env bash
echo "rebar3 \$* REBAR_CONFIG=\$(basename "\${REBAR_CONFIG:-}")" >> "$STUB_LOG"
case "\$*" in
  *compile*) exit $1 ;;
  *eunit*)
    dir=\$(sed -n 's/.*eunit_surefire, \[{dir, "\([^"]*\)"}.*/\1/p' "\$REBAR_CONFIG")
    mkdir -p "\$dir"
    cases=""; for i in \$(seq 1 $3); do cases="\$cases<testcase classname=\"golden_cowboy_integration_tests\" name=\"t\$i\"/>"; done
    printf '<testsuite name="x" tests="%s">%s</testsuite>\n' "$3" "\$cases" > "\$dir/TEST-golden_cowboy_integration_tests.xml"
    printf '<testsuite name="file" tests="0"></testsuite>\n' > "\$dir/TEST-file_golden_cowboy.app.xml"
    exit $2 ;;
esac
exit 0
EOF
  chmod +x "$SANDBOX/bin/rebar3"
}

beam_paths() { # an Elixir path and an Erlang path, each with integration tests
  mkdir -p "$SANDBOX/golden-paths/elixir/plug/integration" "$SANDBOX/golden-paths/erlang/cowboy/integration"
  : > "$SANDBOX/golden-paths/elixir/plug/mix.exs"; : > "$SANDBOX/golden-paths/elixir/plug/integration/items_backends_test.exs"
  printf '{erl_opts, [debug_info]}.\n' > "$SANDBOX/golden-paths/erlang/cowboy/rebar.config"
  : > "$SANDBOX/golden-paths/erlang/cowboy/integration/golden_cowboy_integration_tests.erl"
}

@test "beam: Elixir paths run mix test in MIX_ENV=integration, Erlang paths rebar3 as integration eunit, each with JUnit (B267)" {
  beam_paths; mix_stub 0 0 7; rebar3_stub 0 0 7
  run bash "$RUNNER" beam
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^mix test --formatter ExUnit.CLIFormatter --formatter JUnitFormatter MIX_ENV=integration$' "$STUB_LOG"
  grep -qE '^rebar3 as integration eunit REBAR_CONFIG=.*\.rebar\.config$' "$STUB_LOG"
  grep -q '<testcase' "$SANDBOX/junit/integration-beam/elixir-plug.xml"
  grep -q '<testcase' "$SANDBOX/junit/integration-beam/erlang-cowboy-TEST-golden_cowboy_integration_tests.xml"
  [ ! -e "$SANDBOX/junit/integration-beam/erlang-cowboy-TEST-file_golden_cowboy.app.xml" ]   # surefire's 0-case .app noise
  [[ "$output" == *"golden-integration: beam OK (2 path(s))"* ]]
}

@test "beam: a failed fetch or compile is named as the client install (B267)" {
  beam_paths; mix_stub 1 0 7; rebar3_stub 1 0 7
  run bash "$RUNNER" beam
  [ "$status" -eq 1 ]
  [[ "$output" == *"elixir/plug (client install)"* && "$output" == *"erlang/cowboy (client install)"* ]]
}

@test "beam: a failing suite is named, and a report with no test case verified nothing (B267)" {
  beam_paths; mix_stub 0 2 7; rebar3_stub 0 0 0
  run bash "$RUNNER" beam
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAILED: elixir/plug erlang/cowboy (no integration report)"* ]]
}

@test "beam: no path with integration tests is exit 2: verifying nothing is not a pass (B267)" {
  mkdir -p "$SANDBOX/golden-paths/elixir/plug" "$SANDBOX/golden-paths/erlang/cowboy"; mix_stub 0 0 7; rebar3_stub 0 0 7
  run bash "$RUNNER" beam
  [ "$status" -eq 2 ]
  [[ "$output" == *"no integration tests found for beam"* ]]
}

perl_path() { # perl_path <fw>: a Perl golden path with integration/*.t
  mkdir -p "$SANDBOX/golden-paths/perl/$1/integration"; : > "$SANDBOX/golden-paths/perl/$1/cpanfile"
  printf 'use Test::More; ok 1, "pg"; done_testing;\n' > "$SANDBOX/golden-paths/perl/$1/integration/items_backends.t"
}

@test "perl: Postgres only: the other backends' settings are not required (B268: the long tail)" {
  perl_path mojolicious; stub cpanm 0 ok
  unset GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT
  run bash "$RUNNER" perl
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" != *"valkey"* && "$output" != *"redpanda"* && "$output" != *"minio"* ]]
  grep -qE '^cpanm .*--with-feature=integration .*--installdeps \.' "$STUB_LOG"
  # the lock (2026-12-22): every module resolves through the pinned index, never to CPAN's newest release
  grep -qE '^cpanm .*--mirror-index cpanfile\.index .*--installdeps \.' "$STUB_LOG"
  grep -q '<testcase' "$SANDBOX/junit/integration-perl/perl-mojolicious.xml"
}

@test "perl: a failed cpanm is named as the client install (B268)" {
  perl_path mojolicious; stub cpanm 1 "! Installing DBD::Pg failed"
  run bash "$RUNNER" perl
  [ "$status" -eq 1 ]
  [[ "$output" == *"perl/mojolicious (client install)"* ]]
}

@test "perl: an unreachable Postgres is exit 2, before any test runs (B268)" {
  perl_path mojolicious; stub cpanm 0 ok
  export GOLDEN_DATABASE_URL="postgresql://u:p@127.0.0.1:1/db"
  run bash "$RUNNER" perl
  [ "$status" -eq 2 ]
  [[ "$output" == *"postgres"*"unreachable"* ]]
}

lua_path() { # lua_path <fw>: an OpenResty golden path with integration/*.lua
  mkdir -p "$SANDBOX/golden-paths/lua/$1/integration" "$SANDBOX/golden-paths/lua/$1/lua"
  : > "$SANDBOX/golden-paths/lua/$1/integration/items_backends.lua"
}

resty_stub() { # resty_stub <exit when asked to load pgmoon>: a TAP-printing stand-in for OpenResty's CLI
  cat > "$SANDBOX/bin/resty" <<EOF
#!/usr/bin/env bash
echo "resty \$*" >> "$STUB_LOG"
case "\$*" in *pgmoon*) exit $1 ;; esac
echo "1..1"; echo "ok 1 - the handler on Postgres"
EOF
  chmod +x "$SANDBOX/bin/resty"
}

@test "lua: Postgres only; the files run under resty -I lua through tap2junit, with a JUnit report (B268)" {
  lua_path openresty; resty_stub 0
  unset GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT
  run bash "$RUNNER" lua
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^resty -I lua .*integration/items_backends.lua$' "$STUB_LOG"
  grep -q 'name="the handler on Postgres"' "$SANDBOX/junit/integration-lua/lua-openresty.xml"
}

@test "lua: pgmoon not loadable is the client install, before any test runs (B268)" {
  lua_path openresty; resty_stub 1
  run bash "$RUNNER" lua
  [ "$status" -eq 1 ]
  [[ "$output" == *"lua/openresty (client install)"* ]]
  ! grep -q 'integration/items_backends.lua' "$STUB_LOG"
}

julia_path() { # julia_path <fw>: an Oxygen golden path with integration/*.jl
  mkdir -p "$SANDBOX/golden-paths/julia/$1/integration"
  : > "$SANDBOX/golden-paths/julia/$1/integration/items_backends.jl"
}

julia_stub() { # julia_stub <exit when asked to install the integration environment>: a TAP-printing stand-in
  cat > "$SANDBOX/bin/julia" <<EOF
#!/usr/bin/env bash
echo "julia \$*" >> "$STUB_LOG"
case "\$*" in *instantiate*) exit $1 ;; esac
echo "1..1"; echo "ok 1 - the handler on Postgres"
EOF
  chmod +x "$SANDBOX/bin/julia"
}

@test "julia: Postgres only; the files run in the integration environment through tap2junit, with a JUnit report (B268)" {
  julia_path oxygen; julia_stub 0
  unset GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT
  run bash "$RUNNER" julia
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^julia --project=integration .*instantiate.*LibPQ' "$STUB_LOG" || { cat "$STUB_LOG"; return 1; }
  grep -qE '^julia --project=integration -t 4 .*integration/items_backends.jl$' "$STUB_LOG" || { cat "$STUB_LOG"; return 1; }
  grep -q 'name="the handler on Postgres"' "$SANDBOX/junit/integration-julia/julia-oxygen.xml"
}

@test "julia: an integration environment that does not install is the client install, before any test runs (B268)" {
  julia_path oxygen; julia_stub 1
  run bash "$RUNNER" julia
  [ "$status" -eq 1 ]
  [[ "$output" == *"julia/oxygen (client install)"* ]] || { echo "$output"; return 1; }
  ! grep -q 'integration/items_backends.jl' "$STUB_LOG"
}

r_path() { # r_path <fw>: a plumber golden path with integration/*.R
  mkdir -p "$SANDBOX/golden-paths/r/$1/integration"
  : > "$SANDBOX/golden-paths/r/$1/integration/items_backends.R"
}

rscript_stub() { # rscript_stub <exit when asked to load RPostgres>: a TAP-printing stand-in for Rscript
  cat > "$SANDBOX/bin/Rscript" <<EOF
#!/usr/bin/env bash
echo "Rscript \$*" >> "$STUB_LOG"
case "\$*" in *RPostgres*) exit $1 ;; esac
echo "1..1"; echo "ok 1 - the handler on Postgres"
EOF
  chmod +x "$SANDBOX/bin/Rscript"
}

@test "r: Postgres only; the files run under Rscript through tap2junit, with a JUnit report (B268)" {
  r_path plumber; rscript_stub 0
  unset GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT
  run bash "$RUNNER" r
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^Rscript .*integration/items_backends.R$' "$STUB_LOG" || { cat "$STUB_LOG"; return 1; }
  grep -q 'name="the handler on Postgres"' "$SANDBOX/junit/integration-r/r-plumber.xml"
}

@test "r: RPostgres not loadable is the client install, before any test runs (B268)" {
  r_path plumber; rscript_stub 1
  run bash "$RUNNER" r
  [ "$status" -eq 1 ]
  [[ "$output" == *"r/plumber (client install)"* ]] || { echo "$output"; return 1; }
  ! grep -q 'integration/items_backends.R' "$STUB_LOG"
}

dart_path() { # dart_path <fw>: a shelf golden path whose integration/ package has bin/*.dart
  mkdir -p "$SANDBOX/golden-paths/dart/$1/integration/bin"
  : > "$SANDBOX/golden-paths/dart/$1/integration/bin/items_backends.dart"
}

dart_stub() { # dart_stub <exit for `dart pub get`>: a TAP-printing stand-in for the dart tool
  cat > "$SANDBOX/bin/dart" <<EOF
#!/usr/bin/env bash
echo "dart \$* (in \$(basename "\$PWD"))" >> "$STUB_LOG"
case "\$*" in "pub get"*) exit $1 ;; esac
echo "1..1"; echo "ok 1 - the handler on Postgres"
EOF
  chmod +x "$SANDBOX/bin/dart"
}

@test "dart: Postgres only; the integration package installs, then its bin/ runs through tap2junit (B268)" {
  dart_path shelf; dart_stub 0
  unset GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT
  run bash "$RUNNER" dart
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^dart pub get --enforce-lockfile \(in integration\)$' "$STUB_LOG" || { cat "$STUB_LOG"; return 1; }
  grep -qE '^dart run bin/items_backends.dart \(in integration\)$' "$STUB_LOG" || { cat "$STUB_LOG"; return 1; }
  grep -q 'name="the handler on Postgres"' "$SANDBOX/junit/integration-dart/dart-shelf.xml"
}

@test "dart: an integration package that does not install is the client install, before any test runs (B268)" {
  dart_path shelf; dart_stub 1
  run bash "$RUNNER" dart
  [ "$status" -eq 1 ]
  [[ "$output" == *"dart/shelf (client install)"* ]] || { echo "$output"; return 1; }
  ! grep -q 'items_backends.dart' "$STUB_LOG"
}

swift_path() { # swift_path <fw>: a Vapor golden path with an integration/ package
  mkdir -p "$SANDBOX/golden-paths/swift/$1/integration"
  : > "$SANDBOX/golden-paths/swift/$1/integration/Package.swift"
}

swift_stub() { # swift_stub <exit for `swift build`>: builds a TAP-printing ItemsBackends where SwiftPM would
  cat > "$SANDBOX/bin/swift" <<EOF
#!/usr/bin/env bash
echo "swift \$* (in \$(basename "\$PWD"))" >> "$STUB_LOG"
case "\$*" in
  "build --show-bin-path") echo "\$PWD/.build/debug"; exit 0 ;;
  build*) [ "$1" = 0 ] || exit $1
          mkdir -p .build/debug
          printf '#!/usr/bin/env bash\\necho "1..1"; echo "ok 1 - the handler on Postgres"\\n' > .build/debug/ItemsBackends
          chmod +x .build/debug/ItemsBackends ;;
esac
EOF
  chmod +x "$SANDBOX/bin/swift"
}

@test "swift: Postgres only; the integration package builds, then its binary runs through tap2junit (B268)" {
  swift_path vapor-app; swift_stub 0
  unset GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT
  run bash "$RUNNER" swift
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^swift build \(in integration\)$' "$STUB_LOG" || { cat "$STUB_LOG"; return 1; }
  grep -q 'name="the handler on Postgres"' "$SANDBOX/junit/integration-swift/swift-vapor-app.xml"
}

@test "swift: an integration package that does not build is the client install, before any test runs (B268)" {
  swift_path vapor-app; swift_stub 1
  run bash "$RUNNER" swift
  [ "$status" -eq 1 ]
  [[ "$output" == *"swift/vapor-app (client install)"* ]] || { echo "$output"; return 1; }
  [ ! -e "$SANDBOX/golden-paths/swift/vapor-app/integration/.build/debug/ItemsBackends" ]
}

haskell_path() { # haskell_path <fw>: a Scotty golden path with an integration/ package
  mkdir -p "$SANDBOX/golden-paths/haskell/$1/integration"
  : > "$SANDBOX/golden-paths/haskell/$1/integration/cabal.project"
}

cabal_stub() { # cabal_stub <exit for the build>: builds a TAP-printing items-backends where cabal would
  cat > "$SANDBOX/bin/cabal" <<EOF
#!/usr/bin/env bash
echo "cabal \$* (in \$(basename "\$PWD"))" >> "$STUB_LOG"
case "\$*" in
  "list-bin exe:items-backends") echo "\$PWD/dist/items-backends" ;;
  build*) [ "$1" = 0 ] || exit $1
          mkdir -p dist
          printf '#!/usr/bin/env bash\\necho "1..1"; echo "ok 1 - the handler on Postgres"\\n' > dist/items-backends
          chmod +x dist/items-backends ;;
esac
EOF
  chmod +x "$SANDBOX/bin/cabal"
}

@test "haskell: Postgres only; the integration package builds, then its executable runs through tap2junit (B268)" {
  haskell_path scotty; cabal_stub 0
  unset GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT
  run bash "$RUNNER" haskell
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^cabal build .*exe:items-backends \(in integration\)$' "$STUB_LOG" || { cat "$STUB_LOG"; return 1; }
  grep -q 'name="the handler on Postgres"' "$SANDBOX/junit/integration-haskell/haskell-scotty.xml"
}

@test "haskell: an integration package that does not build is the client install, before any test runs (B268)" {
  haskell_path scotty; cabal_stub 1
  run bash "$RUNNER" haskell
  [ "$status" -eq 1 ]
  [[ "$output" == *"haskell/scotty (client install)"* ]] || { echo "$output"; return 1; }
  [ ! -e "$SANDBOX/golden-paths/haskell/scotty/integration/dist/items-backends" ]
}

ada_path() { # ada_path <fw>: an AWS golden path with an integration/ crate
  mkdir -p "$SANDBOX/golden-paths/ada/$1/integration"
  : > "$SANDBOX/golden-paths/ada/$1/integration/alire.toml"
}

alr_stub() { # alr_stub <exit for the build>: builds a TAP-printing bin/items_backends where alr would
  cat > "$SANDBOX/bin/alr" <<EOF
#!/usr/bin/env bash
echo "alr \$* (in \$(basename "\$PWD"))" >> "$STUB_LOG"
case "\$*" in
  *build*) [ "$1" = 0 ] || exit $1
           mkdir -p bin
           printf '#!/usr/bin/env bash\\necho "1..1"; echo "ok 1 - the handler on Postgres"\\n' > bin/items_backends
           chmod +x bin/items_backends ;;
esac
EOF
  chmod +x "$SANDBOX/bin/alr"
}

@test "ada: Postgres only; the integration crate builds, then its executable runs through tap2junit (B268)" {
  ada_path aws; alr_stub 0
  unset GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT
  run bash "$RUNNER" ada
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^alr -n build.* \(in integration\)$' "$STUB_LOG" || { cat "$STUB_LOG"; return 1; }
  grep -q 'name="the handler on Postgres"' "$SANDBOX/junit/integration-ada/ada-aws.xml"
}

@test "ada: an integration crate that does not build is the client install, before any test runs (B268)" {
  ada_path aws; alr_stub 1
  run bash "$RUNNER" ada
  [ "$status" -eq 1 ]
  [[ "$output" == *"ada/aws (client install)"* ]] || { echo "$output"; return 1; }
  [ ! -e "$SANDBOX/golden-paths/ada/aws/integration/bin/items_backends" ]
}

c_path() { # c_path <fw>: a C golden path with an integration/ CMake project
  mkdir -p "$SANDBOX/golden-paths/c/$1/integration"
  : > "$SANDBOX/golden-paths/c/$1/integration/CMakeLists.txt"
}

c_cmake_stub() { # c_cmake_stub <exit for the build>: builds a TAP-printing build/items_backends where cmake would
  cat > "$SANDBOX/bin/cmake" <<EOF
#!/usr/bin/env bash
echo "cmake \$* (in \$(basename "\$PWD"))" >> "$STUB_LOG"
case "\$*" in
  "--build build"*) [ "$1" = 0 ] || exit $1
                    printf '#!/usr/bin/env bash\\necho "1..1"; echo "ok 1 - the handler on Postgres"\\n' > build/items_backends
                    chmod +x build/items_backends ;;
  "-S . -B build"*) mkdir -p build ;;
esac
EOF
  chmod +x "$SANDBOX/bin/cmake"
}

@test "c: Postgres only; the integration project builds, then its executable runs through tap2junit (B268)" {
  c_path libmicrohttpd; c_cmake_stub 0
  unset GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT
  run bash "$RUNNER" c
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^cmake --build build.* \(in integration\)$' "$STUB_LOG" || { cat "$STUB_LOG"; return 1; }
  grep -q 'name="the handler on Postgres"' "$SANDBOX/junit/integration-c/c-libmicrohttpd.xml"
}

@test "c: an integration project that does not build is the client install, before any test runs (B268)" {
  c_path libmicrohttpd; c_cmake_stub 1
  run bash "$RUNNER" c
  [ "$status" -eq 1 ]
  [[ "$output" == *"c/libmicrohttpd (client install)"* ]] || { echo "$output"; return 1; }
  [ ! -e "$SANDBOX/golden-paths/c/libmicrohttpd/integration/build/items_backends" ]
}

cpp_path() { # cpp_path <fw>: a C++ golden path with an integration/ CMake project
  mkdir -p "$SANDBOX/golden-paths/cpp/$1/integration"
  : > "$SANDBOX/golden-paths/cpp/$1/integration/CMakeLists.txt"
}

@test "cpp: Postgres only; the integration project builds, then its executable runs through tap2junit (B268)" {
  cpp_path httplib; c_cmake_stub 0
  unset GOLDEN_VALKEY_URL GOLDEN_KAFKA_BOOTSTRAP GOLDEN_S3_ENDPOINT
  run bash "$RUNNER" cpp
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qE '^cmake --build build.* \(in integration\)$' "$STUB_LOG" || { cat "$STUB_LOG"; return 1; }
  grep -q 'name="the handler on Postgres"' "$SANDBOX/junit/integration-cpp/cpp-httplib.xml"
}

@test "cpp: an integration project that does not build is the client install, before any test runs (B268)" {
  cpp_path httplib; c_cmake_stub 1
  run bash "$RUNNER" cpp
  [ "$status" -eq 1 ]
  [[ "$output" == *"cpp/httplib (client install)"* ]] || { echo "$output"; return 1; }
}
