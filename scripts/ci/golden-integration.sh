#!/usr/bin/env bash
# golden-integration.sh <ecosystem> — the golden paths' integration tier (B163 deep contract v2; B260).
#
# Runs every golden path's integration/ tests for one language ecosystem against REAL backends: Postgres, Valkey,
# Redpanda and MinIO, which the `golden-integration` workflow starts as Woodpecker services (sidecars). Nothing is
# mocked. Settings come from the environment (GOLDEN_DATABASE_URL, GOLDEN_VALKEY_URL, GOLDEN_KAFKA_BOOTSTRAP,
# GOLDEN_S3_ENDPOINT, ...).
#
# Fails closed: exit 2 for an unknown ecosystem, a backend that does not answer within INTEGRATION_WAIT_S (default
# 180) or no path with integration tests (verifying nothing is not a pass); exit 1 when any path's tests fail, named.
# Tests: scripts/tests/golden-integration.bats. Design: docs/concepts/golden-path-capabilities.md.
set -uo pipefail

# shellcheck source=scripts/lib/junit.sh
. "$(cd "$(dirname "$0")/.." && pwd)/lib/junit.sh"   # wrap_bare_cases(): Trunk counts bare <testcase>s as 0

scripts_dir="$(cd "$(dirname "$0")/.." && pwd)"   # resolved once, before any `cd` into a path
ecosystem="${1:-}"
root="${GOLDEN_PATHS_ROOT:-$(cd "$(dirname "$0")/../.." && pwd)/golden-paths}"
wait_s="${INTEGRATION_WAIT_S:-180}"
junit="${LANG_JUNIT_DIR:-reports/junit}"

# Per ecosystem: the golden paths, how a path is recognised as having integration tests, and how they run.
case "$ecosystem" in
  python) dirs=("$root"/python/*/) pattern='integration/test_*.py' ;;
  node)   dirs=("$root"/node/*/)   pattern='integration/*.integration.js' ;;
  # B263: the JVM paths share one Java module (lab.weyland.golden.shared); Java first, Kotlin/Scala/Clojure join later.
  jvm)    dirs=("$root"/java/*/)   pattern='' ;;
  # B263 batch 2: the same shared Java module in Kotlin (Gradle), Scala (sbt) and Clojure (Leiningen); each needs its
  # own build tool, so each is its own step (and image) in CI.
  kotlin|scala|clojure) dirs=("$root"/"$ecosystem"/*/) pattern='' ;;
  # B264: the Go paths share one Go module (weyland.lab/golden/shared), synced into each as a nested module.
  go)     dirs=("$root"/go/*/)     pattern='' ;;
  # B265: the Rust paths share one crate (golden-shared), synced into each as a workspace member.
  rust)   dirs=("$root"/rust/*/)   pattern='' ;;
  # B266: .NET's backends are a project the app never references; its IntegrationTests project is outside golden.sln.
  dotnet) dirs=("$root"/dotnet/*/) pattern='' ;;
  # B266: Rails and Sinatra share one Ruby module; the clients sit in the Gemfile's optional `integration` group.
  ruby)   dirs=("$root"/ruby/*/)   pattern='integration/*_test.rb' ;;
  # B266: Slim on FrankenPHP; the clients are require-dev (never in the image), Kafka and Postgres are PHP extensions.
  php)    dirs=("$root"/php/*/)    pattern='integration/*Test.php' ;;
  # B267: the BEAM — Phoenix and Plug on one shared Elixir module (mix), Cowboy in Erlang (rebar3); one step, one image.
  beam)   dirs=("$root"/elixir/*/ "$root"/erlang/*/) pattern='' ;;
  # B268: the long tail is Postgres only, by design (the catalog: Valkey, Kafka and S3 are matrix cost without lab value).
  perl)   dirs=("$root"/perl/*/)   pattern='integration/*.t' ;;
  lua)    dirs=("$root"/lua/*/)    pattern='integration/*.lua' ;;
  julia)  dirs=("$root"/julia/*/)  pattern='integration/*.jl' ;;
  r)      dirs=("$root"/r/*/)      pattern='integration/*.R' ;;
  dart)   dirs=("$root"/dart/*/)   pattern='integration/bin/*.dart' ;;
  swift)  dirs=("$root"/swift/*/)  pattern='integration/Package.swift' ;;
  haskell) dirs=("$root"/haskell/*/) pattern='integration/cabal.project' ;;
  ada)     dirs=("$root"/ada/*/)     pattern='integration/alire.toml' ;;
  c)       dirs=("$root"/c/*/)       pattern='integration/CMakeLists.txt' ;;
  cpp)     dirs=("$root"/cpp/*/)     pattern='integration/CMakeLists.txt' ;;
  *) echo "golden-integration: unknown ecosystem '$ecosystem' (known: python, node, jvm, kotlin, scala, clojure, go, rust, dotnet, ruby, php, beam, perl, lua, julia, r, dart, swift, haskell, ada, c, cpp)" >&2; exit 2 ;;
esac

# The backends an ecosystem's integration tier needs: all four, or Postgres alone for the long tail (B268).
case "$ecosystem" in
  perl|lua|julia|r|dart|swift|haskell|ada|c|cpp) backends="postgres" ;;
  *)    backends="postgres valkey redpanda minio" ;;
esac

# has_tests <dir>: the path has integration tests for this ecosystem (JVM: any *IT.java under src/test, at any depth).
has_tests() {
  if [ "$ecosystem" = jvm ] || [ "$ecosystem" = kotlin ]; then
    [ -n "$(find "$1/src/test" -name '*IT.java' -print 2>/dev/null)" ]
  elif [ "$ecosystem" = scala ]; then
    [ -n "$(find "$1/src/test" -name '*IT.scala' -print 2>/dev/null)" ]
  elif [ "$ecosystem" = clojure ]; then
    [ -n "$(find "$1/test" -name '*_it_test.clj' -print 2>/dev/null)" ]
  elif [ "$ecosystem" = go ]; then
    grep -lqx '//go:build backends' "$1"/*_test.go 2>/dev/null
  elif [ "$ecosystem" = rust ]; then
    grep -lq 'golden_shared::integration_tests!' "$1"/src/*.rs 2>/dev/null
  elif [ "$ecosystem" = beam ]; then
    compgen -G "$1/integration/*_test.exs" >/dev/null || compgen -G "$1/integration/*_tests.erl" >/dev/null
  elif [ "$ecosystem" = dotnet ]; then
    [ -f "$1/IntegrationTests/IntegrationTests.csproj" ]
  else
    compgen -G "$1/$pattern" >/dev/null
  fi
}

# run_python / run_node <dir> <junit file>: install the path's clients, then its integration tests. Exit 1 at the
# install marks it "(client install)"; any other failure is the tests'.
run_python() {
  (cd "$1" && pip install --quiet --no-cache-dir -r requirements-test.txt -r requirements-integration.txt) || return 10
  (cd "$1" && pytest -q -p no:cacheprovider integration --junitxml="$2")
}

# JVM (B263): each path's `integration` profile runs only its *IT tests (Failsafe); the clients are provided-scope
# dependencies, on the test classpath. Every Failsafe report is copied out per source (Trunk reads <dir>/<source>/*.xml),
# named after the path. A run that wrote no report verified nothing: 11, never a pass.
run_jvm() {
  local rc=0 reports
  rm -rf -- "${1:?}/target/failsafe-reports"
  (cd "$1" && mvn -B -q -Pintegration verify) || rc=1
  reports=("$1"/target/failsafe-reports/TEST-*.xml)
  [ -f "${reports[0]}" ] || return 11
  for r in "${reports[@]}"; do cp "$r" "${2%.xml}-$(basename "$r")"; done
  return "$rc"
}

# collect_reports <dir> <report glob> <junit file>: copy each JUnit report out per source, named after the path; 11
# when there is none (the tool ran but verified nothing). Each run_* clears its report directory first: sbt and
# test2junit keep earlier runs' reports, which would otherwise upload as if this run had produced them.
collect_reports() {
  local reports
  # shellcheck disable=SC2206  # the glob is the point
  reports=($1/$2)
  [ -f "${reports[0]}" ] || return 11
  for r in "${reports[@]}"; do cp "$r" "${3%.xml}-$(basename "$r")"; done
}

# Kotlin (Gradle): the integrationTest task runs only the *IT tests; the unit `test` task excludes them.
run_kotlin() {
  local rc=0
  rm -rf -- "${1:?}/build/test-results/integrationTest"
  (cd "$1" && gradle --no-daemon -q integrationTest) || rc=1
  collect_reports "$1" 'build/test-results/integrationTest/TEST-*.xml' "$2" || return 11
  return "$rc"
}

# Scala (sbt): -Dintegration=true makes the build's test filter run only the *IT suites.
run_scala() {
  local rc=0
  rm -rf -- "${1:?}/target/test-reports"
  (cd "$1" && sbt -batch -Dintegration=true test) || rc=1
  collect_reports "$1" 'target/test-reports/TEST-*.xml' "$2" || return 11
  return "$rc"
}

# Clojure (Leiningen): the integration profile selects only ^:integration tests; test2junit (owner-approved 1.4.4, from
# the lein user profile, as the test-clojure lane does) writes the reports.
run_clojure() {
  local rc=0
  rm -rf -- "${1:?}/test2junit"
  (cd "$1" && lein with-profile +integration test2junit) || rc=1
  collect_reports "$1" 'test2junit/xml/*.xml' "$2" || return 11
  return "$rc"
}

# Go (B264): the backend clients compile only under the `backends` build tag, so the tagged tests are invisible to the
# unit lane. Each path runs its own API-level tests and the shared module's adapter tests (by import path: the synced
# copy is a nested module the path's go.sum covers); gotestsum writes the JUnit report. `-run Integration` matching
# nothing exits 0 ("no tests to run"), so a report with no <testcase> is 11, never a pass.
run_go() {
  (cd "$1" && go mod download) || return 10
  if ! command -v gotestsum >/dev/null 2>&1; then
    echo "golden-integration: gotestsum is not on PATH, so there is no JUnit report" >&2
    return 11
  fi
  local rc=0
  (cd "$1" && gotestsum --format standard-verbose --junitfile "$2" -- -tags backends -run Integration -count=1 \
      . weyland.lab/golden/shared) || rc=1
  grep -q '<testcase' "$2" 2>/dev/null || return 11
  return "$rc"
}

# Rust (B265): the backend clients compile only with the `backends` feature, and the tests that use them are named
# *integration*, so the unit lane never runs them. Each path runs its own API test and the shared crate's adapter
# tests (a workspace member) through cargo-nextest (sha-pinned, as test-rust installs it), which writes the JUnit.
# A filter matching nothing verifies nothing: a report with no <testcase> is 11, never a pass.
run_rust() {
  (cd "$1" && cargo fetch --locked) || return 10
  if ! command -v cargo-nextest >/dev/null 2>&1; then
    echo "golden-integration: cargo-nextest is not on PATH, so there is no JUnit report" >&2
    return 11
  fi
  local cfg="$2.nextest.toml" rc=0
  printf '[profile.default.junit]\npath = "%s"\n' "$2" > "$cfg"
  (cd "$1" && cargo nextest run --workspace --locked --features backends --config-file "$cfg" -E 'test(integration)') || rc=1
  rm -f "$cfg"
  grep -q '<testcase' "$2" 2>/dev/null || return 11
  return "$rc"
}

# .NET (B266): the IntegrationTests project (outside golden.sln, so the unit lane never builds it) through the JUnit
# logger the test-dotnet step extracts (JunitXml.TestLogger, sha-pinned) into JUNIT_LOGGER_DIR. No logger, or a
# report with no <testcase>, is 11: nothing verified is never a pass.
run_dotnet() {
  if [ ! -d "${JUNIT_LOGGER_DIR:-}" ]; then
    echo "golden-integration: JUNIT_LOGGER_DIR is not set, so there is no JUnit report" >&2
    return 11
  fi
  local rc=0
  (cd "$1" && dotnet test IntegrationTests/IntegrationTests.csproj --nologo --test-adapter-path "$JUNIT_LOGGER_DIR" \
      --logger "junit;LogFilePath=$2") || rc=1
  grep -q '<testcase' "$2" 2>/dev/null || return 11
  return "$rc"
}

# Ruby (B266): the optional `integration` group (BUNDLE_WITH=integration) plus minitest-reporters (the version the
# test-ruby step pins), through a CI-only Gemfile on top of the path's locked gems, as run-lang-tests.sh does for the
# unit lane; scripts/ci/ruby_junit_setup.rb turns the JUnit reporter on. It writes one report per test class: each is
# copied out as <path>-<report>.xml. No reporter version, or no <testcase>, is 11: nothing verified is never a pass.
run_ruby() {
  if [ -z "${RUBY_JUNIT_REPORTERS_VERSION:-}" ]; then
    echo "golden-integration: RUBY_JUNIT_REPORTERS_VERSION is not set, so there is no JUnit report" >&2
    return 11
  fi
  local gemfile="${2%.xml}.Gemfile" junit_dir="${2%.xml}.d" rc=0 r
  printf 'eval_gemfile "%s"\ngem "minitest-reporters", "%s"\n' "$1/Gemfile" "$RUBY_JUNIT_REPORTERS_VERSION" > "$gemfile"
  cp "$1/Gemfile.lock" "$gemfile.lock"
  rm -rf -- "$junit_dir"
  mkdir -p "$junit_dir" # the JUnit reporter does not create its directory (run-lang-tests.sh makes it too)
  if ! (cd "$1" && BUNDLE_GEMFILE="$gemfile" BUNDLE_WITH=integration bundle install --quiet); then
    rm -f "$gemfile" "$gemfile.lock"
    return 10
  fi
  (cd "$1" && BUNDLE_GEMFILE="$gemfile" BUNDLE_WITH=integration WEYLAND_JUNIT_DIR="$junit_dir" \
      RUBYOPT="-r$scripts_dir/ci/ruby_junit_setup.rb" bundle exec rake test:integration) || rc=1
  rm -f "$gemfile" "$gemfile.lock"
  for r in "$junit_dir"/*.xml; do
    [ -f "$r" ] && cp "$r" "${2%.xml}-$(basename "$r")"
  done
  rm -rf -- "$junit_dir"
  grep -qs '<testcase' "${2%.xml}"-*.xml || return 11
  return "$rc"
}

# BEAM (B267). Elixir: the clients are `only: :integration` deps and backends/ compiles only in MIX_ENV=integration;
# junit_formatter writes _build/integration/lib/<app>/test-junit-report.xml. Erlang: the clients and backends/ are the
# rebar3 `integration` profile; eunit's surefire report goes where a generated copy of rebar.config says (the template
# carries no CI plumbing, as run-lang-tests.sh does), minus surefire's 0-case TEST-file_<app>.app.xml.
run_beam() {
  if [ -f "$1/mix.exs" ]; then
    (cd "$1" && MIX_ENV=integration mix deps.get >/dev/null) || return 10
    local rc=0 r
    (cd "$1" && MIX_ENV=integration mix test --formatter ExUnit.CLIFormatter --formatter JUnitFormatter) || rc=1
    for r in "$1"/_build/integration/lib/*/test-junit-report.xml; do [ -f "$r" ] && cp "$r" "$2"; done
    grep -qs '<testcase' "$2" || return 11
    return "$rc"
  fi
  local config="${2%.xml}.rebar.config" junit_dir="${2%.xml}.d" rc=0 r
  { cat "$1/rebar.config"; printf '\n{eunit_opts, [{report, {eunit_surefire, [{dir, "%s"}]}}]}.\n' "$junit_dir"; } > "$config"
  rm -rf -- "$junit_dir"
  mkdir -p "$junit_dir"
  if ! (cd "$1" && REBAR_CONFIG="$config" rebar3 as integration compile); then
    rm -f "$config"
    return 10
  fi
  (cd "$1" && REBAR_CONFIG="$config" rebar3 as integration eunit) || rc=1
  rm -f "$config" "$junit_dir"/TEST-file_*.xml
  for r in "$junit_dir"/*.xml; do
    [ -f "$r" ] && cp "$r" "${2%.xml}-$(basename "$r")"
  done
  rm -rf -- "$junit_dir"
  grep -qs '<testcase' "${2%.xml}"-*.xml || return 11
  return "$rc"
}

# Perl (B268): Mojo::Pg and DBD::Pg are the cpanfile's `integration` feature, installed here only (the step brings libpq);
# the tests are TAP, and scripts/ci/tap2junit.pl (core Perl's TAP::Parser) runs them and writes the JUnit report.
run_perl() {
  # --mirror-index: every module resolves to its cpanfile pin (cpanfile.index, scripts/perl-lock-index.py), 2026-12-22
  (cd "$1" && cpanm --quiet --notest --with-feature=integration --mirror-index cpanfile.index \
    --mirror https://cpan.metacpan.org --installdeps .) || return 10
  local rc=0
  (cd "$1" && perl "$scripts_dir/ci/tap2junit.pl" "$2" integration/*.t) || rc=1
  grep -qs '<testcase' "$2" || return 11
  return "$rc"
}

# Lua (B268): pgmoon (and lua-resty-openssl, for Postgres's SCRAM login) are installed by the integration-lua step only;
# the tests are resty scripts printing TAP (cosockets need OpenResty's CLI), turned into JUnit by tap2junit.
run_lua() {
  (cd "$1" && resty -I lua -e 'require "pgmoon"') || {
    echo "golden-integration: pgmoon does not load in $1 (the integration-lua step installs it)" >&2; return 10; }
  local rc=0
  (cd "$1" && TAP_EXEC="resty -I lua" perl "$scripts_dir/ci/tap2junit.pl" "$2" integration/*.lua) || rc=1
  grep -qs '<testcase' "$2" || return 11
  return "$rc"
}

# Julia (B268): each path's integration/ environment (the path + LibPQ, its own Manifest) is installed here, since it
# lives in the path rather than the image; the tests print TAP, turned into JUnit by tap2junit. Four threads, so the
# concurrent-open test's tasks run in parallel.
run_julia() {
  (cd "$1" && julia --project=integration -e 'using Pkg; Pkg.instantiate(); using LibPQ') || {
    echo "golden-integration: the integration environment does not install in $1" >&2; return 10; }
  local rc=0
  (cd "$1" && TAP_EXEC="julia --project=integration -t 4" perl "$scripts_dir/ci/tap2junit.pl" "$2" integration/*.jl) || rc=1
  grep -qs '<testcase' "$2" || return 11
  return "$rc"
}

# R (B268): RPostgres and DBI (from the dated Posit snapshot) are installed by the integration-r step only; the tests
# print TAP, turned into JUnit by tap2junit.
run_r() {
  (cd "$1" && Rscript -e 'library(RPostgres); library(DBI)') || {
    echo "golden-integration: RPostgres does not load in $1 (the integration-r step installs it)" >&2; return 10; }
  local rc=0
  (cd "$1" && TAP_EXEC="Rscript" perl "$scripts_dir/ci/tap2junit.pl" "$2" integration/*.R) || rc=1
  grep -qs '<testcase' "$2" || return 11
  return "$rc"
}

# Dart (B268): integration/ is a package of its own (the path + postgres; Dart has no optional dependencies), installed
# from its lock here; its bin/ scripts print TAP, turned into JUnit by tap2junit.
run_dart() {
  (cd "$1/integration" && dart pub get --enforce-lockfile) || {
    echo "golden-integration: the integration package does not install in $1" >&2; return 10; }
  local rc=0
  (cd "$1/integration" && TAP_EXEC="dart run" perl "$scripts_dir/ci/tap2junit.pl" "$2" bin/*.dart) || rc=1
  grep -qs '<testcase' "$2" || return 11
  return "$rc"
}

# Swift (B268): integration/ is a package of its own (the path + PostgresNIO; Swift has no optional dependencies),
# built here from its own Package.resolved; its ItemsBackends binary prints TAP, run by tap2junit as-is (TAP_EXEC=env).
run_swift() {
  (cd "$1/integration" && swift build ${SWIFT_BUILD_JOBS:+-j "$SWIFT_BUILD_JOBS"}) || {   # the step's memory cap
    echo "golden-integration: the integration package does not build in $1" >&2; return 10; }
  local bin rc=0
  bin="$(cd "$1/integration" && swift build --show-bin-path)/ItemsBackends"
  [ -x "$bin" ] || { echo "golden-integration: no ItemsBackends binary at $bin" >&2; return 10; }
  (cd "$1/integration" && TAP_EXEC="env" perl "$scripts_dir/ci/tap2junit.pl" "$2" "$bin") || rc=1
  grep -qs '<testcase' "$2" || return 11
  return "$rc"
}

# Haskell (B268): integration/ is a package of its own (the path + postgresql-simple; Haskell has no optional
# dependencies), built here from its own freeze; its items-backends executable prints TAP, run by tap2junit as-is.
run_haskell() {
  (cd "$1/integration" && cabal build ${CABAL_BUILD_JOBS:+--jobs="$CABAL_BUILD_JOBS"} exe:items-backends) || {
    echo "golden-integration: the integration package does not build in $1" >&2; return 10; }
  local bin rc=0
  bin="$(cd "$1/integration" && cabal list-bin exe:items-backends 2>/dev/null)"
  [ -x "$bin" ] || { echo "golden-integration: no items-backends executable at '$bin'" >&2; return 10; }
  (cd "$1/integration" && TAP_EXEC="env" perl "$scripts_dir/ci/tap2junit.pl" "$2" "$bin") || rc=1
  grep -qs '<testcase' "$2" || return 11
  return "$rc"
}

# Ada (B268): integration/ is an Alire crate of its own (the path by path pin + gnatcoll_postgres; libpq-dev from the
# step's image), so the service's build never carries a Postgres client. A crate that does not build is the client
# install, named, before any test runs; its TAP program reports through tap2junit like Haskell's.
run_ada() {
  (cd "$1/integration" && alr -n build ${ADA_BUILD_JOBS:+-- -j"$ADA_BUILD_JOBS"}) || {
    echo "golden-integration: the integration crate does not build in $1" >&2; return 10; }
  local bin="$1/integration/bin/items_backends" rc=0
  [ -x "$bin" ] || { echo "golden-integration: no items_backends executable at '$bin'" >&2; return 10; }
  (cd "$1/integration" && TAP_EXEC="env" perl "$scripts_dir/ci/tap2junit.pl" "$2" "$bin") || rc=1
  grep -qs '<testcase' "$2" || return 11
  return "$rc"
}

# C and C++ (B268): integration/ is a CMake project of its own (the path's sources + the libpq or libpqxx store; libpq-dev
# from the step's image), so the service's build never links libpq. A project that does not build is the client
# install, named, before any test runs; its TAP program reports through tap2junit.
run_c() { run_cmake_tap "$@"; }
run_cpp() { run_cmake_tap "$@"; }

run_cmake_tap() {
  (cd "$1/integration" && cmake -S . -B build >/dev/null && cmake --build build ${C_BUILD_JOBS:+-j "$C_BUILD_JOBS"}) || {
    echo "golden-integration: the integration project does not build in $1" >&2; return 10; }
  local bin="$1/integration/build/items_backends" rc=0
  [ -x "$bin" ] || { echo "golden-integration: no items_backends executable at '$bin'" >&2; return 10; }
  (cd "$1/integration" && TAP_EXEC="env" perl "$scripts_dir/ci/tap2junit.pl" "$2" "$bin") || rc=1
  grep -qs '<testcase' "$2" || return 11
  return "$rc"
}

# PHP (B266): predis and aws-sdk-php are require-dev, so `composer install` brings them from the committed lock; Postgres
# and Kafka are the pdo_pgsql and rdkafka extensions, which the integration-php step builds into its image first. A
# missing extension is the client install, named, before any test runs. PHPUnit writes the JUnit report.
run_php() {
  if ! php -r 'exit(extension_loaded("pdo_pgsql") && extension_loaded("rdkafka") ? 0 : 1);'; then
    echo "golden-integration: the pdo_pgsql and rdkafka extensions are not both loaded (install-php-extensions)" >&2
    return 10
  fi
  (cd "$1" && composer install --no-interaction --no-progress -q) || return 10
  local rc=0
  (cd "$1" && vendor/bin/phpunit -c phpunit-integration.xml --log-junit "$2") || rc=1
  grep -qs '<testcase' "$2" || return 11
  return "$rc"
}

# Node (B262): the clients are devDependencies, so `npm ci` installs them from the lockfile. A path with a build
# script (TypeScript) is built first: its integration tests load dist/. The tests are *.integration.js, never
# *.test.js, so the unit lanes never discover them; node's own runner writes the JUnit report.
run_node() {
  (cd "$1" && npm ci --no-audit --no-fund --loglevel=error) || return 10
  if grep -q '"build"[[:space:]]*:' "$1/package.json"; then
    (cd "$1" && npm run --silent build) || return 10
  fi
  local rc=0
  (cd "$1" && node --test --test-reporter=spec --test-reporter-destination=stdout \
      --test-reporter=junit --test-reporter-destination="$2" integration/*.integration.js) || rc=$?
  wrap_bare_cases "$2"        # node puts top-level test() cases straight under <testsuites>: Trunk counts those as 0
  return "$rc"
}

# host:port of each backend, from its URL (scheme://[user[:pass]@]host:port[/...]) or a bare host:port.
hostport() { local u="${1#*://}"; u="${u##*@}"; echo "${u%%/*}"; }

wait_for() { # wait_for <name> <host:port>
  local name="$1" hp="$2" deadline=$((SECONDS + wait_s))
  until (exec 3<>"/dev/tcp/${hp%:*}/${hp##*:}") 2>/dev/null; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "golden-integration: backend $name ($hp) unreachable after ${wait_s}s" >&2
      return 1
    fi
    sleep 2
  done
  echo "golden-integration: $name answers at $hp"
}

for pair in "postgres:${GOLDEN_DATABASE_URL:-}" "valkey:${GOLDEN_VALKEY_URL:-}" \
            "redpanda:${GOLDEN_KAFKA_BOOTSTRAP:-}" "minio:${GOLDEN_S3_ENDPOINT:-}"; do
  name="${pair%%:*}" url="${pair#*:}"
  case " $backends " in *" $name "*) ;; *) continue ;; esac   # a backend this ecosystem does not use
  [ -n "$url" ] || { echo "golden-integration: backend $name has no setting; unreachable" >&2; exit 2; }
  wait_for "$name" "$(hostport "$url")" || exit 2
done

# trunk-upload.sh reads <dir>/<source>/*.xml, one source per subdirectory (CI #740: a top-level file was "no JUnit
# reports"); the source is this step's name. Absolute NOW: each path's tests run after a cd (CI #739).
mkdir -p "$junit/integration-$ecosystem"
junit="$(cd "$junit/integration-$ecosystem" && pwd)"
ran=0 failed=()
for dir in "${dirs[@]}"; do
  dir="${dir%/}"
  has_tests "$dir" || continue
  path="${dir#"$root"/}" ran=$((ran + 1))
  echo "=== integration: $path ==="
  "run_$ecosystem" "$dir" "$junit/${path//\//-}.xml"
  case $? in
    0) ;;
    10) failed+=("$path (client install)") ;;
    11) failed+=("$path (no integration report)") ;;
    *) failed+=("$path") ;;
  esac
done

if [ "$ran" -eq 0 ]; then
  echo "golden-integration: no integration tests found for $ecosystem under $root; nothing was verified" >&2
  exit 2
fi
if [ "${#failed[@]}" -gt 0 ]; then
  echo "golden-integration: FAILED: ${failed[*]}" >&2
  exit 1
fi
echo "golden-integration: $ecosystem OK ($ran path(s))"
