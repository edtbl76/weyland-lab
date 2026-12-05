#!/usr/bin/env bash
#
# coverage-ratchet.sh — per-language coverage RATCHET (B88 gap #1).
#
# THE PROBLEM. Exactly one test lane (Go) writes a coverage profile, and nothing reads it — a number
# produced and discarded. Tests can rot to near-zero while CI stays green, which is the
# absence-as-success pattern the whole B88 effort exists to remove, sitting inside the test harness.
#
# WHY A RATCHET, NOT AN 80% FLOOR. A hard threshold on lanes that are mostly hello-world fixtures
# (Rust has no production code yet; Java is two Flink modules) either fails on day one or forces fake
# tests to pad the number — and coverage % is the metric that most invites gaming. A threshold that
# fires on honest low coverage gets muted, the same argument this repo keeps making about
# permanently-lit alerts. So the ratchet fails ONLY when coverage DROPS against a committed baseline:
# new untested code is caught, existing gaps are not a false alarm, and a number that only has to
# not-decrease cannot be gamed upward.
#
# USAGE
#   coverage-ratchet.sh run <lang>            run <lang>'s tests with coverage, ratchet every project
#   coverage-ratchet.sh compare <key> <pct> <baseline-file>   the pure ratchet step (unit-tested)
#   coverage-ratchet.sh --supports <lang>     exit 0 if a coverage extractor exists for <lang>
#   coverage-ratchet.sh measure <lang> <dir>  one project's coverage figure, no baseline (B266)
#
# EXIT CODES
#   0  coverage held or improved (baseline recorded/updated)
#   1  coverage REGRESSED against the baseline           -> a real finding
#   2  the ratchet could not run (missing tool, bad number, unknown language) -> broken lane
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/lib/lang-fixtures.sh
. "$REPO_ROOT/scripts/lib/lang-fixtures.sh"   # resolve_fixture(): golden path by default (B153 switch)
SCAN_ROOT="${WEYLAND_LANG_SCAN_ROOT:-$REPO_ROOT}"
FIXTURE_DIR="${WEYLAND_LANG_FIXTURE_DIR:-$REPO_ROOT/tests/lang}"
BASELINE_FILE="${WEYLAND_COVERAGE_BASELINE:-$REPO_ROOT/tests/lang/coverage-baseline.tsv}"

# A drop smaller than this (percentage points) is float noise, not a regression: `go tool cover` and
# pytest-cov round differently run to run. Small enough that a real one-test deletion still trips it.
TOLERANCE="0.1"

die() { printf '%s\n' "$*" >&2; exit 2; }

# is_number <s> — a bare decimal, nothing else. "N/A", "", "42%" all fail.
is_number() { case "$1" in ''|*[!0-9.]*) return 1 ;; *) return 0 ;; esac; }

# compare <key> <pct> <baseline-file> — THE PURE RATCHET. No toolchain, no I/O beyond the baseline.
compare() {
  local key="$1" pct="$2" file="$3" prev
  is_number "$pct" || die "RATCHET BROKEN: coverage for $key is not a number: '$pct'
An unparseable figure means extraction failed; treating it as 0 or as a skip would both lie."

  [ -f "$file" ] || : > "$file"
  prev="$(awk -F'\t' -v k="$key" '$1==k{print $2; exit}' "$file")"

  if [ -z "$prev" ]; then
    printf '%s\t%s\n' "$key" "$pct" >> "$file"
    printf 'baseline recorded: %s = %s%%\n' "$key" "$pct"
    return 0
  fi

  # drop = prev - pct ; regression when drop > TOLERANCE
  local regressed
  regressed="$(awk -v p="$prev" -v n="$pct" -v t="$TOLERANCE" 'BEGIN{print ((p-n)>t)?1:0}')"
  if [ "$regressed" = "1" ]; then
    printf 'COVERAGE REGRESSED: %s dropped %s%% -> %s%% (baseline held, not rewritten down)\n' \
      "$key" "$prev" "$pct" >&2
    return 1
  fi

  # held or improved — ratchet the baseline UP to the new figure when it rose.
  local rose
  rose="$(awk -v p="$prev" -v n="$pct" 'BEGIN{print (n>p)?1:0}')"
  if [ "$rose" = "1" ]; then
    local tmp; tmp="$(mktemp)"
    awk -F'\t' -v k="$key" -v n="$pct" 'BEGIN{OFS="\t"} $1==k{$2=n} {print}' "$file" > "$tmp"
    mv "$tmp" "$file"
    printf 'coverage improved: %s %s%% -> %s%% (baseline ratcheted up)\n' "$key" "$prev" "$pct"
  else
    printf 'coverage held: %s = %s%%\n' "$key" "$pct"
  fi
  return 0
}

# ── per-language coverage EXTRACTORS ─────────────────────────────────────────────────────────────
# Each runs the project's tests with coverage on and prints ONE total line-coverage percentage.
# Native where possible (no extra dependency); the few that need a tool name it so a missing one is
# a broken lane (exit 2), never a silent pass.
# supports <lang> — has a MEANINGFUL coverage extractor. Shell is deliberately absent: see
# EXCLUDED_SHELL below. Everything else in the test-lane set is ratcheted.
supports() { case "$1" in python|java|go|rust|typescript|javascript|react|nextjs|dotnet|ruby|php|elixir|erlang|perl|lua|julia|r|dart|swift|haskell|ada|c|cpp|flutter|react-native|kotlin|scala|clojure) return 0 ;; *) return 1 ;; esac; }

# SHELL IS INTENTIONALLY NOT RATCHETED, and this is a decision, not an oversight.
#  (1) kcov (the only shell line-coverage tool) is not in Alpine repos, and the shell test lane runs
#      on bats/bats:latest (Alpine). It would need a separate image built solely for coverage.
#  (2) More fundamentally, line-coverage of a shell ORCHESTRATOR measures almost nothing here. These
#      scripts are tested by stubbing every external (git/gh/kubectl/...) and asserting the DECISION
#      the script reaches (see scripts/tests/helper.bash) — a script can be exhaustively tested at
#      modest line coverage, or hit high line coverage while asserting nothing. Forcing a kcov
#      toolchain onto the lane with the least-meaningful metric is effort chasing a number that lies.
# Excluded LOUDLY (a `run shell` says so) rather than silently skipped — a silent skip is the
# absence-as-success this whole ratchet exists to prevent.
is_excluded_shell() { [ "$1" = shell ]; }

need() { command -v "$1" >/dev/null 2>&1 || die "RATCHET BROKEN: $2 needs \`$1\`, not on PATH"; }

cov_go() { # <dir> -> total %
  need go go
  ( cd "$1" && go test -cover -coverprofile=/tmp/cov.out ./... >/dev/null 2>&1
    go tool cover -func=/tmp/cov.out 2>/dev/null | awk '/^total:/{gsub(/%/,"",$3); print $3}' )
}

cov_python() { # pytest-cov; term-report's TOTAL row for the ratchet, + a Cobertura coverage.xml side-effect
  # The XML is written INTO the project dir (cd "$1" first) so its <sources> root matches the SonarQube
  # scan's /usr/src layout, and the weekly sonar-scan CronJob consumes it via sonar.python.coverage.reportPaths.
  # It goes to a FILE, not stdout, so the term-report pipe below is unaffected; CI ignores the file entirely.
  need pytest pytest
  ( cd "$1" && pytest -q -p no:cacheprovider --ignore=selfcheck --ignore=integration \
      --cov=. --cov-report=term-missing --cov-report=xml:coverage.xml 2>/dev/null \
      | awk '/^TOTAL/{gsub(/%/,"",$NF); print $NF}' )
}

cov_node() { # node 22+ built-in coverage; parse the "all files" summary line
  need node node
  ( cd "$1" || return
    if [ -f package.json ] && node -e 'process.exit((require("./package.json").scripts||{}).test?0:1)' 2>/dev/null; then
      npm test --silent -- --coverage 2>/dev/null | awk -F'|' '/All files/{gsub(/ /,"",$2); print $2; exit}'
    else
      node --test --experimental-test-coverage 2>/dev/null \
        | awk '/all files/{for(i=1;i<=NF;i++) if($i ~ /^[0-9.]+$/){print $i; exit}}'
    fi )
}

cov_java() { # jacoco line-coverage from the CSV report (INSTRUCTION or LINE cols)
  need mvn mvn
  ( cd "$1" && mvn -q -B -Djacoco.skip=false org.jacoco:jacoco-maven-plugin:prepare-agent test \
       org.jacoco:jacoco-maven-plugin:report >/dev/null 2>&1
    local csv; csv="$(find . -name jacoco.csv -path '*/site/*' 2>/dev/null | head -1)"
    [ -f "$csv" ] || return 0
    awk -F, 'NR>1{miss+=$4; cov+=$5} END{ if((miss+cov)>0) printf "%.1f", cov*100/(miss+cov) }' "$csv" )
}

cov_rust() { # cargo-llvm-cov reports a TOTAL line %; the standard rust coverage tool
  need cargo cargo
  command -v cargo-llvm-cov >/dev/null 2>&1 || die "RATCHET BROKEN: rust coverage needs \`cargo-llvm-cov\` (cargo install cargo-llvm-cov)"
  ( cd "$1" && cargo llvm-cov --summary-only 2>/dev/null \
      | awk '/^TOTAL/{for(i=1;i<=NF;i++) if($i ~ /%$/){gsub(/%/,"",$i); print $i; exit}}' )
}

# B266/B267. Each reads the report its tool writes (formats observed against the real tools in their CI images, then
# pinned in scripts/tests/coverage-ratchet.bats). A stale report is removed first, so an old figure can never stand
# in for a run that wrote nothing.
cov_dotnet() { # coverlet.collector (the test project's) writes Cobertura; the root line-rate is the figure
  need dotnet dotnet
  ( cd "$1" && find . -type d -name TestResults -prune -exec rm -rf {} + \
      && dotnet test --collect "XPlat Code Coverage" --filter "Category!=selfcheck" >/dev/null 2>&1
    f="$(find . -path '*/TestResults/*' -name coverage.cobertura.xml | head -1)"
    [ -n "$f" ] && sed -n 's/.*<coverage line-rate="\([0-9.]*\)".*/\1/p' "$f" | head -1 | awk '{printf "%.2f\n", $1 * 100}' )
}

cov_ruby() { # SimpleCov (started in test/test_helper.rb) writes coverage/.last_run.json
  need bundle bundle
  ( cd "$1" && rm -f coverage/.last_run.json && bundle exec rake test >/dev/null 2>&1
    [ -f coverage/.last_run.json ] && sed -n 's/.*"line": *\([0-9.]*\).*/\1/p' coverage/.last_run.json | head -1 )
}

cov_php() { # PHPUnit over pcov; phpunit.xml.dist's <source> names what is measured
  ( cd "$1" && [ -x vendor/bin/phpunit ] && vendor/bin/phpunit --exclude-group selfcheck --coverage-text \
      --only-summary-for-coverage-text --colors=never 2>/dev/null \
      | awk '/^ *Lines:/{gsub(/%/,"",$2); print $2; exit}' )
}

cov_elixir() { # mix test --cover (Elixir's own); the "| Total" row
  need mix mix
  ( cd "$1" && mix test --cover 2>/dev/null | awk '/\| *Total *$/{gsub(/%/,"",$1); print $1; exit}' )
}

cov_erlang() { # rebar3's own cover; the "total" row of `rebar3 cover --verbose`
  need rebar3 rebar3
  ( cd "$1" && rebar3 eunit --cover >/dev/null 2>&1
    rebar3 cover --verbose 2>/dev/null | awk -F'|' '$2 ~ /^ *total *$/{gsub(/[ %]/,"",$3); print $3; exit}' )
}

cov_perl() { # Devel::Cover over prove; the summary's Total row, statement column (Perl has no line figure)
  need prove prove; need cover Devel::Cover
  ( cd "$1" && rm -rf cover_db
    HARNESS_PERL_SWITCHES='-MDevel::Cover=-silent,1,+select,^lib/,+ignore,^t/' prove -l t/ >/dev/null 2>&1
    cover -summary -select '^lib/' 2>/dev/null | awk '$1=="Total"{print $2; exit}' )
}

cov_lua() { # busted --coverage (luacov); .luacov names what is measured; the report's Total row
  need busted busted; need luacov luacov
  ( cd "$1" && rm -f luacov.stats.out luacov.report.out && busted --coverage >/dev/null 2>&1
    luacov >/dev/null 2>&1 && awk '$1=="Total"{gsub(/%/,"",$4); print $4; exit}' luacov.report.out )
}

cov_julia() { # Julia's own --code-coverage (Pkg.test(coverage=true)): one .cov per source file PER PROCESS (the servers
  # the process tests start inherit the flag), merged per line: code if any process says so, covered if any ran it
  need julia julia
  ( cd "$1" && find src -name '*.cov' -delete 2>/dev/null
    julia --project=. -e 'using Pkg; Pkg.test(coverage=true)' >/dev/null 2>&1
    set -- src/*.cov; [ -f "$1" ] || exit 0
    awk '{ k = FILENAME; sub(/\.[0-9]+\.cov$/, "", k); k = k ":" FNR }
         $1 != "-" { code[k] = 1 } $1 + 0 > 0 { hit[k] = 1 }
         END { for (k in code) n++; for (k in hit) h++; if (n) printf "%.2f\n", 100 * h / n }' "$@" )
}

cov_r() { # covr::file_coverage: R/*.R (# nocov marks what the unit lane cannot reach) under tests/test-*.R
  need Rscript Rscript
  ( cd "$1" && Rscript -e 'GOLDEN_DIR <- getwd()
      cov <- covr::file_coverage(sort(list.files("R", pattern = "[.]R$", full.names = TRUE)),
                                 sort(list.files("tests", pattern = "^test-.*[.]R$", full.names = TRUE)))
      cat(sprintf("covr-total: %.2f\n", covr::percent_coverage(cov)))' 2>/dev/null \
      | awk '/^covr-total: /{print $2; exit}' )
}

cov_dart() { # coverage's test_with_coverage (globally activated in the lane): lcov over the package's lib/, LH/LF summed
  need dart dart
  local out; out="$(mktemp -d)"
  ( cd "$1" && dart pub global run coverage:test_with_coverage --out "$out" >/dev/null 2>&1
    [ -f "$out/lcov.info" ] && awk -F: '/^LF:/{lf+=$2} /^LH:/{lh+=$2} END{if (lf) printf "%.2f\n", 100 * lh / lf}' "$out/lcov.info" )
}

# ── B163 close-out: the JVM paths outside Java (owner-approved JaCoCo 0.8.16, lein-cloverage 1.2.4). Like cov_java, the
#    figure is JaCoCo's INSTRUCTION counters over everything the tests load, the shared integration module included. ──
JACOCO_VERSION="0.8.16"
jacoco_instructions() { # <csv>: covered / (missed + covered) instructions, as cov_java reads its CSV
  awk -F, 'NR>1{miss+=$4; cov+=$5} END{ if((miss+cov)>0) printf "%.1f", cov*100/(miss+cov) }' "$1"
}

cov_kotlin() { # Gradle's built-in jacoco plugin, applied by an init script (the project's build is untouched)
  need gradle gradle
  ( cd "$1" || exit 0
    rm -rf build/reports/jacoco   # an earlier run's report is never read
    gradle --no-daemon -q test --init-script "$REPO_ROOT/scripts/lib/jacoco.init.gradle" >/dev/null 2>&1
    csv="build/reports/jacoco/test/jacocoTestReport.csv"
    [ -f "$csv" ] && jacoco_instructions "$csv" )
}

jacoco_jars() { # fetch JaCoCo's agent and CLI into $JACOCO_DIR once, each checked against Maven Central's SHA-1
  local dir="${JACOCO_DIR:-$HOME/.cache/weyland-jacoco}" base="https://repo1.maven.org/maven2/org/jacoco" f want have
  mkdir -p "$dir" || die "RATCHET BROKEN: cannot create $dir"
  for f in "org.jacoco.agent/$JACOCO_VERSION/org.jacoco.agent-$JACOCO_VERSION-runtime.jar" \
           "org.jacoco.cli/$JACOCO_VERSION/org.jacoco.cli-$JACOCO_VERSION-nodeps.jar"; do
    [ -f "$dir/${f##*/}" ] && continue
    need curl "the JaCoCo download"; need sha1sum "the JaCoCo download"
    curl -sfL -o "$dir/${f##*/}.part" "$base/$f" || { rm -f "$dir/${f##*/}.part"; die "RATCHET BROKEN: could not download ${f##*/}"; }
    want="$(curl -sfL "$base/$f.sha1" | cut -c1-40)"
    have="$(sha1sum "$dir/${f##*/}.part" | cut -c1-40)"
    if [ -z "$want" ] || [ "$want" != "$have" ]; then
      rm -f "$dir/${f##*/}.part"
      die "RATCHET BROKEN: ${f##*/} does not match Maven Central's SHA-1 (want '$want', got '$have'); refusing it"
    fi
    mv "$dir/${f##*/}.part" "$dir/${f##*/}"
  done
  printf '%s\n' "$dir"
}

cov_scala() { # the JaCoCo agent on sbt's JVM (the tests run in-process), over the project's own top-level packages
  # (Scala and the shared Java integration module, both under src/main); then JaCoCo's CLI writes the CSV from the
  # compiled classes
  need sbt sbt; need java java
  local jars; jars="$(jacoco_jars)" || exit 2
  ( cd "$1" || exit 0
    includes="$(grep -rhoE '^package [A-Za-z0-9_.]+' src/main 2>/dev/null | awk '{split($2, p, "."); print p[1] ".*"}' | sort -u | paste -sd: -)"
    [ -n "$includes" ] || exit 0
    out="$(mktemp -d)"
    sbt -batch "-J-javaagent:$jars/org.jacoco.agent-$JACOCO_VERSION-runtime.jar=destfile=$out/jacoco.exec,includes=$includes" test >/dev/null 2>&1
    [ -f "$out/jacoco.exec" ] || exit 0
    classes="$(find target -type d -path '*/scala-*/classes' 2>/dev/null | head -1)"
    [ -n "$classes" ] || exit 0
    java -jar "$jars/org.jacoco.cli-$JACOCO_VERSION-nodeps.jar" report "$out/jacoco.exec" --classfiles "$classes" \
      --sourcefiles src/main/scala --sourcefiles src/main/java --csv "$out/jacoco.csv" >/dev/null 2>&1
    [ -f "$out/jacoco.csv" ] && jacoco_instructions "$out/jacoco.csv" )
}

cov_clojure() { # cloverage (lein-cloverage in the Lein user profile, as test2junit): Clojure compiles at runtime, so
  # JaCoCo cannot map its classes. The project's :default test selector keeps the selfcheck and integration tests out.
  need lein lein
  local out; out="$(mktemp -d)"
  ( cd "$1" && lein cloverage --lcov --selector :default --output "$out" >/dev/null 2>&1
    [ -f "$out/lcov.info" ] && awk -F: '/^LF:/{lf+=$2} /^LH:/{lh+=$2} END{if (lf) printf "%.2f\n", 100 * lh / lf}' "$out/lcov.info" )
}

cov_flutter() { # B270: Flutter's own `flutter test --coverage`, written to a fresh path (never an earlier run's
  # coverage/lcov.info): lcov over the package's lib/, LH/LF summed
  need flutter flutter
  local out; out="$(mktemp -d)"
  ( cd "$1" && flutter test --coverage --coverage-path "$out/lcov.info" >/dev/null 2>&1
    [ -f "$out/lcov.info" ] && awk -F: '/^LF:/{lf+=$2} /^LH:/{lh+=$2} END{if (lf) printf "%.2f\n", 100 * lh / lf}' "$out/lcov.info" )
}

cov_swift() { # the package's own Sources/ through llvm-cov. Not SwiftPM's codecov JSON: it covers every dependency, and
  # building it outgrew the 4Gi step (CI #784, exit 137, after every test had passed). Build with coverage, run the tests
  # with LLVM_PROFILE_FILE (the Run servers the process tests start inherit it), merge, report over Sources/ across the
  # test objects and the package's executables; the TOTAL row's lines, to two decimals
  need swift swift; need llvm-profdata llvm-profdata; need llvm-cov llvm-cov
  ( cd "$1" && prof="$(mktemp -d)"
    swift build --build-tests --enable-code-coverage ${SWIFT_BUILD_JOBS:+-j "$SWIFT_BUILD_JOBS"} >/dev/null 2>&1 || exit 0
    LLVM_PROFILE_FILE="$prof/%p.profraw" swift test --skip-build >/dev/null 2>&1   # pass/fail is the test lane's verdict
    set -- "$prof"/*.profraw; [ -f "$1" ] || exit 0
    llvm-profdata merge -sparse "$@" -o "$prof/merged.profdata" 2>/dev/null || exit 0
    bin="$(swift build --show-bin-path)"
    mapfile -t objects < <(find "$bin" -maxdepth 1 -type f -perm -u+x \( -name '*.so' -o ! -name '*.*' \) ! -name '*-test-runner' | sort)
    [ "${#objects[@]}" -gt 0 ] || exit 0
    extra=(); for o in "${objects[@]:1}"; do extra+=(-object "$o"); done
    mapfile -t sources < <(find "$PWD/Sources" -name '*.swift' | sort)
    llvm-cov report "${objects[0]}" "${extra[@]}" -instr-profile "$prof/merged.profdata" "${sources[@]}" 2>/dev/null \
      | awk '$1 == "TOTAL" && $8 > 0 { printf "%.2f\n", 100 * ($8 - $9) / $8; exit }' )
}

cov_haskell() { # GHC's hpc: the contract suite's tix over the library's mix (Main, the suite itself, excluded); the
  # "expressions used" counts, to two decimals (hpc's own percentage is rounded to a whole number)
  need cabal cabal; need hpc hpc
  ( cd "$1" && find dist-newstyle -name '*.tix' -delete 2>/dev/null
    cabal test contract --enable-coverage ${CABAL_BUILD_JOBS:+--jobs="$CABAL_BUILD_JOBS"} >/dev/null 2>&1
    tix="$(find dist-newstyle -path '*/t/contract/hpc/vanilla/tix/contract.tix' 2>/dev/null | head -1)"
    mix="$(find dist-newstyle -type d -path '*/build/extra-compilation-artifacts/hpc/vanilla/mix' -not -path '*/t/*' 2>/dev/null | head -1)"
    [ -n "$tix" ] && [ -n "$mix" ] || exit 0
    hpc report "$tix" --hpcdir="$mix" --exclude=Main 2>/dev/null \
      | awk '/expressions used/{ gsub(/[()]/, "", $4); split($4, a, "/"); if (a[2]) printf "%.2f\n", 100 * a[1] / a[2]; exit }' )
}

cov_ada() { # GCC's gcov: build with GOLDEN_COVERAGE=yes (the project's own units instrumented, the dependencies as
  # built), run the AUnit runner (its process tests run the instrumented server too), then gcov over the service's own
  # src/*.adb; executed and instrumented lines summed. gcov from the Alire toolchain (alr exec), so it matches the GNAT
  # that compiled; the runner's pass/fail is the test lane's verdict
  need alr alr
  ( cd "$1" && find obj -name '*.gcda' -delete 2>/dev/null
    GOLDEN_COVERAGE=yes alr -n build ${ADA_BUILD_JOBS:+-- -j"$ADA_BUILD_JOBS"} >/dev/null 2>&1 || exit 0
    [ -x bin/test_runner ] || exit 0
    ./bin/test_runner >/dev/null 2>&1
    mapfile -t units < <(find src -maxdepth 1 -name '*.adb' | sort)
    [ "${#units[@]}" -gt 0 ] || exit 0
    alr -n exec -- gcov -n -o obj "${units[@]}" 2>/dev/null \
      | awk -v src="$PWD/src/" '/^File /{ f = $2; gsub(/'"'"'/, "", f); own = (index(f, src) == 1 && f ~ /\.adb$/ \
                                                && index(substr(f, length(src) + 1), "/") == 0); next }
             own && /^Lines executed:/{ split($2, a, ":"); pct = a[2]; sub(/%/, "", pct); run += pct * $4 / 100; all += $4; own = 0 }
             END { if (all > 0) printf "%.2f\n", 100 * run / all }' )
}

cov_c() { cov_cmake_gcov "$1" c; }
cov_cpp() { cov_cmake_gcov "$1" cpp; }

cov_cmake_gcov() { # <dir> <ext>: GCC's gcov for a CMake project (C, C++): a separate coverage build
  # (-DGOLDEN_COVERAGE=ON, build-cov/), the test program run (its process tests run the instrumented server too), then
  # gcov over every .gcda the run wrote, keeping the project's own src/*.<ext> (gcov names files by absolute path, and
  # reports headers, fetched libraries and the system's inline code too); lines summed. The program's pass/fail is the
  # test lane's verdict
  need cmake cmake; need gcov gcov
  local ext="$2"
  ( cd "$1" && rm -rf build-cov
    cmake -S . -B build-cov -DGOLDEN_COVERAGE=ON >/dev/null 2>&1 || exit 0
    cmake --build build-cov --target unit_tests ${C_BUILD_JOBS:+-j "$C_BUILD_JOBS"} >/dev/null 2>&1 || exit 0
    [ -x build-cov/unit_tests ] || exit 0
    ./build-cov/unit_tests >/dev/null 2>&1
    mapfile -t data < <(find build-cov -name '*.gcda' | sort)
    [ "${#data[@]}" -gt 0 ] || exit 0
    gcov -n "${data[@]}" 2>/dev/null \
      | awk -v src="$PWD/src/" -v ext=".$ext" '/^File /{ f = $2; gsub(/'"'"'/, "", f); own = (index(f, src) == 1 \
                                                && substr(f, length(f) - length(ext) + 1) == ext \
                                                && index(substr(f, length(src) + 1), "/") == 0); next }
             own && /^Lines executed:/{ split($2, a, ":"); pct = a[2]; sub(/%/, "", pct); run += pct * $4 / 100; all += $4; own = 0 }
             END { if (all > 0) printf "%.2f\n", 100 * run / all }' )
}

extract() { # extract <lang> <dir>
  case "$1" in
    go) cov_go "$2" ;;
    python) cov_python "$2" ;;
    typescript|javascript|react|nextjs|react-native) cov_node "$2" ;;
    flutter) cov_flutter "$2" ;;
    kotlin) cov_kotlin "$2" ;;
    scala) cov_scala "$2" ;;
    clojure) cov_clojure "$2" ;;
    java) cov_java "$2" ;;
    rust) cov_rust "$2" ;;
    dotnet) cov_dotnet "$2" ;;
    ruby) cov_ruby "$2" ;;
    php) cov_php "$2" ;;
    elixir) cov_elixir "$2" ;;
    erlang) cov_erlang "$2" ;;
    perl) cov_perl "$2" ;;
    lua) cov_lua "$2" ;;
    julia) cov_julia "$2" ;;
    r) cov_r "$2" ;;
    dart) cov_dart "$2" ;;
    swift) cov_swift "$2" ;;
    haskell) cov_haskell "$2" ;;
    ada) cov_ada "$2" ;;
    c) cov_c "$2" ;;
    cpp) cov_cpp "$2" ;;
    *) return 1 ;;
  esac
}

# run <lang> — ratchet every discovered project (fixture + real), aggregate the verdict.
run_lang() {
  local lang="$1"
  if is_excluded_shell "$lang"; then
    printf 'shell: coverage NOT ratcheted by design — line-coverage of an orchestrator that is\n'
    printf 'tested by asserting decisions (stubbed externals) measures almost nothing. See the\n'
    printf 'EXCLUDED note in coverage-ratchet.sh. This is a deliberate skip, reported not hidden.\n'
    exit 0
  fi
  supports "$lang" || die "unknown language: '$lang'
valid (ratcheted): python java go rust typescript javascript react nextjs dotnet ruby php elixir erlang perl lua julia r dart swift haskell ada c cpp flutter react-native kotlin scala clojure   (shell: excluded by design)"
  local fixture; fixture="$(resolve_fixture "$lang" "$REPO_ROOT")"
  local -a targets=("$fixture")
  local d
  while IFS= read -r d; do
    [ -n "$d" ] || continue
    case "$d" in "$FIXTURE_DIR"|"$FIXTURE_DIR"/*) continue ;; esac
    [ "$d" = "$fixture" ] && continue
    targets+=("$d")
  done < <(bash "$REPO_ROOT/scripts/run-lang-tests.sh" "$lang" --list-roots 2>/dev/null | sed -n 's/^project: //p')

  local worst=0 d pct key rc
  for d in "${targets[@]}"; do
    pct="$(extract "$lang" "$d")"
    # An empty result = extraction produced nothing. That is a broken lane, not 0% — the same
    # distinction the test lanes draw between "found no tests" and "tests failed".
    [ -n "$pct" ] || { printf 'RATCHET BROKEN: no coverage figure for %s in %s\n' "$lang" "$d" >&2; exit 2; }
    key="$lang:${d#$SCAN_ROOT/}"
    compare "$key" "$pct" "$BASELINE_FILE"; rc=$?
    [ "$rc" -eq 2 ] && exit 2
    [ "$rc" -eq 1 ] && worst=1
  done
  [ "$worst" -eq 0 ] || { printf '%s: coverage regressed in at least one project.\n' "$lang" >&2; exit 1; }
  printf 'OK — %s: coverage held or improved across %d project(s).\n' "$lang" "${#targets[@]}"
}

main() {
  [ $# -ge 1 ] || die "usage: coverage-ratchet.sh <run <lang>|compare <key> <pct> <file>|--supports <lang>>"
  case "$1" in
    --supports) shift; supports "${1:-}" && exit 0 || exit 2 ;;
    compare)    shift; [ $# -eq 3 ] || die "usage: compare <key> <pct> <baseline-file>"; compare "$1" "$2" "$3" ;;
    run)        shift; [ $# -eq 1 ] || die "usage: run <lang>"; run_lang "$1" ;;
    # measure <lang> <dir>: one project's figure, no baseline (the extractors' own tests use it)
    measure)    shift; [ $# -eq 2 ] || die "usage: measure <lang> <dir>"; supports "$1" || die "unknown language: '$1'"
                pct="$(extract "$1" "$2")"
                [ -n "$pct" ] || die "RATCHET BROKEN: no coverage figure for $1 in $2"
                printf '%s\n' "$pct" ;;
    *)          die "unknown command: '$1'" ;;
  esac
}

main "$@"
