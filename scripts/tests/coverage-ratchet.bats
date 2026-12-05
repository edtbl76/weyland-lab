#!/usr/bin/env bats
#
# scripts/coverage-ratchet.sh — per-language coverage RATCHET (B88 gap #1).
#
# WHY A RATCHET, NOT AN 80% FLOOR. `org.md` names an 80% line-coverage floor, but a hard threshold
# on lanes that are mostly hello-world fixtures (Rust has no production code, Java is 2 modules)
# either fails on day one or forces fake tests to pad the number — and coverage % is the metric that
# most invites gaming (80% testing getters). A threshold that fires on honest low coverage gets
# muted, the same failure this repo keeps naming about permanently-lit alerts. The ratchet fails ONLY
# when coverage DROPS against a committed baseline: new untested code is caught, existing gaps are
# not a false alarm, and a number that only has to not-decrease cannot be gamed upward.
#
# WHY THIS EXISTS AT ALL. Exactly one lane (Go) writes a coverage profile today and NOTHING reads it
# — a number produced and discarded, which is the absence-as-success pattern in its purest form.
#
# EXIT CODES mirror the test lanes:
#   0  coverage held or improved (baseline recorded/updated)
#   1  coverage REGRESSED against the baseline  -> a real finding
#   2  the ratchet could not run                -> broken lane (missing tool, unparseable number)

load helper

setup() {
  setup_stubs
  R="$REPO_ROOT/scripts/coverage-ratchet.sh"
  SANDBOX="$(mktemp -d)"
  BASELINE="$SANDBOX/baseline.tsv"
  export SANDBOX BASELINE
}

teardown() {
  teardown_stubs
  [ -n "${SANDBOX:-}" ] && [ -d "$SANDBOX" ] && rm -rf "$SANDBOX"
  return 0
}

# The ratchet's pure comparison is exposed as `compare <key> <pct> <baseline-file>` so it is testable
# without any real toolchain. The per-language extraction is integration-tested separately.

@test "a brand-new project RECORDS its baseline and passes (nothing to regress against)" {
  run bash "$R" compare go:/svc/a 42.0 "$BASELINE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"baseline"* || "$output" == *"recorded"* ]]
  grep -q "go:/svc/a	42.0" "$BASELINE"
}

@test "coverage HOLDING at the baseline passes" {
  printf 'go:/svc/a\t42.0\n' > "$BASELINE"
  run bash "$R" compare go:/svc/a 42.0 "$BASELINE"
  [ "$status" -eq 0 ]
}

@test "coverage IMPROVING passes AND ratchets the baseline up" {
  printf 'go:/svc/a\t42.0\n' > "$BASELINE"
  run bash "$R" compare go:/svc/a 57.3 "$BASELINE"
  [ "$status" -eq 0 ]
  grep -q "go:/svc/a	57.3" "$BASELINE"
  ! grep -q "42.0" "$BASELINE"
}

@test "coverage DROPPING fails with exit 1 and names both numbers" {
  printf 'go:/svc/a\t80.0\n' > "$BASELINE"
  run bash "$R" compare go:/svc/a 71.5 "$BASELINE"
  [ "$status" -eq 1 ]
  [[ "$output" == *"80"* ]]
  [[ "$output" == *"71.5"* ]]
  # A regression must NOT quietly rewrite the baseline downward — that would launder the drop away.
  grep -q "go:/svc/a	80.0" "$BASELINE"
}

@test "a sub-tolerance wobble does NOT fail (float noise is not a regression)" {
  # go tool cover and pytest-cov round differently run to run; a 0.05 flicker must not page.
  printf 'go:/svc/a\t80.00\n' > "$BASELINE"
  run bash "$R" compare go:/svc/a 79.98 "$BASELINE"
  [ "$status" -eq 0 ]
}

@test "a drop BEYOND tolerance does fail" {
  printf 'go:/svc/a\t80.00\n' > "$BASELINE"
  run bash "$R" compare go:/svc/a 79.0 "$BASELINE"
  [ "$status" -eq 1 ]
}

@test "an unparseable coverage number is a BROKEN ratchet (2), never a silent pass" {
  # If extraction returns garbage, treating it as 0 would fail every project, and treating it as
  # "skip" would pass everything. Both are wrong: the ratchet could not do its job -> exit 2.
  run bash "$R" compare go:/svc/a "N/A" "$BASELINE"
  [ "$status" -eq 2 ]
  [[ "$output" == *"parse"* || "$output" == *"number"* ]]
}

@test "each project ratchets independently — one dropping doesn't hide another holding" {
  printf 'go:/svc/a\t80.0\ngo:/svc/b\t50.0\n' > "$BASELINE"
  run bash "$R" compare go:/svc/b 50.0 "$BASELINE"
  [ "$status" -eq 0 ]
  # /svc/a's line is untouched by a /svc/b comparison.
  grep -q "go:/svc/a	80.0" "$BASELINE"
}

# ---------------------------------------------------------------------------
# Argument handling
# ---------------------------------------------------------------------------

@test "an unknown language is refused" {
  run bash "$R" run cobol
  [ "$status" -eq 2 ]
  [[ "$output" == *"cobol"* ]]
}

@test "every RATCHETED language has a coverage extractor (shell is deliberately excluded)" {
  for lang in python java go rust typescript javascript react nextjs; do
    run bash "$R" --supports "$lang"
    [ "$status" -eq 0 ] || { echo "no coverage extractor for $lang"; return 1; }
  done
}

@test "shell coverage is EXCLUDED, and the skip is reported loudly, not silent" {
  # A silent skip would be the exact absence-as-success this ratchet exists to prevent. `run shell`
  # must exit 0 AND say why, and --supports shell must be false so nothing treats it as covered.
  run bash "$R" --supports shell
  [ "$status" -ne 0 ]
  run bash "$R" run shell
  [ "$status" -eq 0 ]
  [[ "$output" == *"NOT ratcheted"* || "$output" == *"deliberate"* ]]
}

# ── B266/B267: .NET, Ruby, PHP, Elixir and Erlang extractors. Each stub writes the report its real tool writes (the
#    formats were confirmed against the real tools in their CI images before these stubs encoded them). ──────────

@test "every B266/B267 language has a coverage extractor" {
  for lang in dotnet ruby php elixir erlang; do
    run bash "$R" --supports "$lang"
    [ "$status" -eq 0 ] || { echo "no coverage extractor for $lang"; return 1; }
  done
}

@test "dotnet: the Cobertura line-rate coverlet writes is the figure (B266)" {
  mkdir -p "$SANDBOX/p"
  cat > "$STUB_DIR/dotnet" <<'EOF'
#!/usr/bin/env bash
mkdir -p TestResults/3f2a; printf '<?xml version="1.0"?>\n<coverage line-rate="0.6543" branch-rate="0.5" version="1.9">\n</coverage>\n' > TestResults/3f2a/coverage.cobertura.xml
EOF
  chmod +x "$STUB_DIR/dotnet"
  run bash "$R" measure dotnet "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "65.43" ] || { echo "$output"; return 1; }
}

@test "ruby: SimpleCov's .last_run.json line figure is the figure (B266)" {
  mkdir -p "$SANDBOX/p"
  cat > "$STUB_DIR/bundle" <<'EOF'
#!/usr/bin/env bash
mkdir -p coverage; printf '{\n  "result": {\n    "line": 71.52\n  }\n}\n' > coverage/.last_run.json
EOF
  chmod +x "$STUB_DIR/bundle"
  run bash "$R" measure ruby "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "71.52" ] || { echo "$output"; return 1; }
}

@test "php: PHPUnit's text summary Lines figure is the figure (B266)" {
  mkdir -p "$SANDBOX/p/vendor/bin"
  # Quoted heredocs: each stub prints its report verbatim (a nested printf read "% (" as a format specifier).
  cat > "$SANDBOX/p/vendor/bin/phpunit" <<'STUB'
#!/usr/bin/env bash
cat <<'REPORT'
Code Coverage Report Summary:
  Classes: 20.00% (2/10)
  Methods: 61.11% (22/36)
  Lines:   82.35% (140/170)
REPORT
STUB
  chmod +x "$SANDBOX/p/vendor/bin/phpunit"
  run bash "$R" measure php "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "82.35" ] || { echo "$output"; return 1; }
}

@test "elixir: mix test --cover's [TOTAL] figure is the figure (B267)" {
  mkdir -p "$SANDBOX/p"
  cat > "$STUB_DIR/mix" <<'STUB'
#!/usr/bin/env bash
cat <<'REPORT'
Percentage | Module
-----------|--------------------------
    76.30% | Golden.Http
-----------|--------------------------
    68.12% | Total
REPORT
STUB
  chmod +x "$STUB_DIR/mix"
  run bash "$R" measure elixir "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "68.12" ] || { echo "$output"; return 1; }
}

@test "erlang: rebar3 cover's total row is the figure (B267)" {
  mkdir -p "$SANDBOX/p"
  cat > "$STUB_DIR/rebar3" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *verbose*) cat <<'REPORT'
  |-------------------------|------------|
  |                 module  |  coverage  |
  |-------------------------|------------|
  |            golden_http  |       91%  |
  |-------------------------|------------|
  |                  total  |       73%  |
  |-------------------------|------------|
REPORT
  ;;
esac
STUB
  chmod +x "$STUB_DIR/rebar3"
  run bash "$R" measure erlang "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "73" ] || { echo "$output"; return 1; }
}

# ── B268: the long tail. The stubs print what Devel::Cover 1.52 and luacov 0.16.0 printed for the real golden paths. ──

@test "perl: Devel::Cover's Total row, statement column, is the figure (B268)" {
  mkdir -p "$SANDBOX/p"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB_DIR/prove"
  cat > "$STUB_DIR/cover" <<'STUB'
#!/usr/bin/env bash
cat <<'REPORT'
---------------------------- ------ ------ ------ ------ ------ ------
File                           stmt   bran   cond    sub   time  total
---------------------------- ------ ------ ------ ------ ------ ------
lib/Golden/Http.pm            100.0   92.8   76.9  100.0    0.8   96.0
Total                          92.5   70.0   62.5   94.6  100.0   88.1
---------------------------- ------ ------ ------ ------ ------ ------
REPORT
STUB
  chmod +x "$STUB_DIR/prove" "$STUB_DIR/cover"
  run bash "$R" measure perl "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "92.5" ] || { echo "$output"; return 1; }
}

@test "lua: luacov's report Total row is the figure (B268)" {
  mkdir -p "$SANDBOX/p"
  printf '#!/usr/bin/env bash\n: > luacov.stats.out\n' > "$STUB_DIR/busted"
  cat > "$STUB_DIR/luacov" <<'STUB'
#!/usr/bin/env bash
cat > luacov.report.out <<'REPORT'
Summary
==============================================================================

File                    Hits Missed Coverage
--------------------------------------------
lua/golden/app.lua      88   6      93.62%
--------------------------------------------
Total                   211  8      96.35%
REPORT
STUB
  chmod +x "$STUB_DIR/busted" "$STUB_DIR/luacov"
  run bash "$R" measure lua "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "96.35" ] || { echo "$output"; return 1; }
}

@test "lua: a leftover report from an earlier run is never read as this run's figure (B268)" {
  mkdir -p "$SANDBOX/p"
  printf 'Total                   1  0      99.99%%\n' > "$SANDBOX/p/luacov.report.out"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB_DIR/busted"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB_DIR/luacov"
  chmod +x "$STUB_DIR/busted" "$STUB_DIR/luacov"
  run bash "$R" measure lua "$SANDBOX/p"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"RATCHET BROKEN"* ]] || { echo "$output"; return 1; }
}

@test "julia: the .cov files of every process are merged per source line (B268)" {
  mkdir -p "$SANDBOX/p/src"
  # Two processes (the test process and a server it started) each wrote a .cov for src/a.jl: line 1 is not code,
  # lines 2-4 are; process 100 ran line 2, process 200 ran line 3, nobody ran line 4 -> 2 of 3 lines = 66.67.
  cat > "$STUB_DIR/julia" <<'STUB'
#!/usr/bin/env bash
printf '        - # comment\n        3 f() = 1\n        0 g() = 2\n        0 h() = 3\n' > src/a.jl.100.cov
printf '        - # comment\n        0 f() = 1\n        2 g() = 2\n        0 h() = 3\n' > src/a.jl.200.cov
STUB
  chmod +x "$STUB_DIR/julia"
  run bash "$R" measure julia "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "66.67" ] || { echo "$output"; return 1; }
}

@test "julia: .cov files left by an earlier run are cleared, never counted (B268)" {
  mkdir -p "$SANDBOX/p/src"
  printf '        5 f() = 1\n' > "$SANDBOX/p/src/old.jl.9.cov"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB_DIR/julia"
  chmod +x "$STUB_DIR/julia"
  run bash "$R" measure julia "$SANDBOX/p"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"RATCHET BROKEN"* ]] || { echo "$output"; return 1; }
}

@test "r: covr's file_coverage over R/ is the figure (B268)" {
  mkdir -p "$SANDBOX/p/R" "$SANDBOX/p/tests"
  # the real run prints testthat's chatter before the extractor's own marker line
  cat > "$STUB_DIR/Rscript" <<'STUB'
#!/usr/bin/env bash
echo "Test passed with 2 successes."
echo "covr-total: 80.77"
STUB
  chmod +x "$STUB_DIR/Rscript"
  run bash "$R" measure r "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "80.77" ] || { echo "$output"; return 1; }
}

@test "r: a run that never prints the figure is a BROKEN ratchet (B268)" {
  mkdir -p "$SANDBOX/p/R" "$SANDBOX/p/tests"
  printf '#!/usr/bin/env bash\necho "Error: there is no package called covr"\nexit 1\n' > "$STUB_DIR/Rscript"
  chmod +x "$STUB_DIR/Rscript"
  run bash "$R" measure r "$SANDBOX/p"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"RATCHET BROKEN"* ]] || { echo "$output"; return 1; }
}

@test "dart: test_with_coverage's lcov, LH over LF summed across files, is the figure (B268)" {
  mkdir -p "$SANDBOX/p"
  # writes lcov.info into the --out directory, as coverage 1.16.0's test_with_coverage does
  cat > "$STUB_DIR/dart" <<'STUB'
#!/usr/bin/env bash
out=""; while [ $# -gt 0 ]; do [ "$1" = "--out" ] && out="$2"; shift; done
mkdir -p "$out"
printf 'SF:/p/lib/src/a.dart\nDA:1,1\nLF:100\nLH:80\nend_of_record\nSF:/p/lib/src/b.dart\nLF:109\nLH:78\nend_of_record\n' > "$out/lcov.info"
STUB
  chmod +x "$STUB_DIR/dart"
  run bash "$R" measure dart "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "75.60" ] || { echo "$output"; return 1; }
}

@test "dart: a run that wrote no lcov is a BROKEN ratchet (B268)" {
  mkdir -p "$SANDBOX/p/coverage"
  printf 'LF:10\nLH:10\n' > "$SANDBOX/p/coverage/lcov.info"   # an earlier run's report, never read
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB_DIR/dart"
  chmod +x "$STUB_DIR/dart"
  run bash "$R" measure dart "$SANDBOX/p"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"RATCHET BROKEN"* ]] || { echo "$output"; return 1; }
}

@test "swift: llvm-cov over the package's own Sources/, across its test object and executables, is the figure (B268)" {
  mkdir -p "$SANDBOX/p/Sources/App" "$SANDBOX/p/bin"
  : > "$SANDBOX/p/Sources/App/App.swift"
  # SwiftPM's own codecov JSON covers every dependency and, building it, outgrew the 4Gi step (CI #784, exit 137):
  # the extractor builds with coverage, runs the tests with LLVM_PROFILE_FILE, merges, and reports over Sources/.
  cat > "$STUB_DIR/swift" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "build --show-bin-path") echo "$PWD/bin" ;;
  "build --build-tests --enable-code-coverage"*) printf 'x' > bin/AppTests.so; printf 'x' > bin/Run; chmod +x bin/AppTests.so bin/Run ;;
  "test --skip-build") : > "${LLVM_PROFILE_FILE%%\%p.profraw}1.profraw" ;;
esac
STUB
  cat > "$STUB_DIR/llvm-profdata" <<'STUB'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do [ "$1" = -o ] && : > "$2"; shift; done
STUB
  cat > "$STUB_DIR/llvm-cov" <<'STUB'
#!/usr/bin/env bash
case "$*" in *"-object"*"/Sources/App/App.swift"*) ;; *) echo "llvm-cov stub: unexpected $*" >&2; exit 1 ;; esac
echo "Filename   Regions  Missed Regions  Cover  Functions  Missed Functions  Executed  Lines  Missed Lines  Cover"
echo "TOTAL          197               13  93.40%        92                 7    92.39%    437            13  97.03%"
STUB
  chmod +x "$STUB_DIR/swift" "$STUB_DIR/llvm-profdata" "$STUB_DIR/llvm-cov"
  run bash "$R" measure swift "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "97.03" ] || { echo "$output"; return 1; }
}

@test "swift: a run that wrote no profiles is a BROKEN ratchet, never a figure (B268)" {
  mkdir -p "$SANDBOX/p/Sources" "$SANDBOX/p/bin"
  cat > "$STUB_DIR/swift" <<'STUB'
#!/usr/bin/env bash
case "$*" in "build --show-bin-path") echo "$PWD/bin" ;; "test --skip-build") exit 1 ;; esac
STUB
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB_DIR/llvm-profdata"
  printf '#!/usr/bin/env bash\necho "TOTAL 1 0 100%% 1 0 100%% 10 0 100.00%%"\n' > "$STUB_DIR/llvm-cov"
  chmod +x "$STUB_DIR/swift" "$STUB_DIR/llvm-profdata" "$STUB_DIR/llvm-cov"
  run bash "$R" measure swift "$SANDBOX/p"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"RATCHET BROKEN"* ]] || { echo "$output"; return 1; }
}

@test "cpp: gcov over the project's own src/*.cpp from a coverage build, summed, is the figure (B268)" {
  mkdir -p "$SANDBOX/p/src"
  : > "$SANDBOX/p/src/app.cpp"; : > "$SANDBOX/p/src/golden.hpp"
  # the C flow with .cpp sources; a header, the fetched libraries (build-cov/_deps) and the system's are not the figure
  cat > "$STUB_DIR/cmake" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "-S . -B build-cov -DGOLDEN_COVERAGE=ON") mkdir -p build-cov ;;
  "--build build-cov --target unit_tests"*)
    mkdir -p build-cov/CMakeFiles/core.dir/src; : > build-cov/CMakeFiles/core.dir/src/app.cpp.gcda
    printf '#!/bin/sh\nexit 0\n' > build-cov/unit_tests; chmod +x build-cov/unit_tests ;;
  *) echo "cmake stub: unexpected $*" >&2; exit 1 ;;
esac
STUB
  cat > "$STUB_DIR/gcov" <<'STUB'
#!/usr/bin/env bash
echo "File '$PWD/src/app.cpp'"; echo "Lines executed:75.00% of 400"
echo "File '$PWD/src/golden.hpp'"; echo "Lines executed:10.00% of 50"
echo "File '$PWD/build-cov/_deps/httplib-src/httplib.h'"; echo "Lines executed:20.00% of 5000"
echo "File '/usr/include/c++/14/bits/basic_string.h'"; echo "Lines executed:5.00% of 900"
STUB
  chmod +x "$STUB_DIR/cmake" "$STUB_DIR/gcov"
  run bash "$R" measure cpp "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "75.00" ] || { echo "$output"; return 1; }
}

@test "c: gcov over the project's own src/*.c from a coverage build, summed, is the figure (B268)" {
  mkdir -p "$SANDBOX/p/src"
  : > "$SANDBOX/p/src/app.c"; : > "$SANDBOX/p/src/main.c"
  # configure must ask for the instrumented build; gcov names files by absolute path (observed: gcc 14.3's gcov), and
  # it also reports the system headers' inline code, which is not the project's
  cat > "$STUB_DIR/cmake" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  "-S . -B build-cov -DGOLDEN_COVERAGE=ON") mkdir -p build-cov ;;
  "--build build-cov --target unit_tests"*)
    mkdir -p build-cov/CMakeFiles/core.dir/src
    : > build-cov/CMakeFiles/core.dir/src/app.c.gcda; : > build-cov/CMakeFiles/core.dir/src/main.c.gcda
    printf '#!/bin/sh\nexit 0\n' > build-cov/unit_tests; chmod +x build-cov/unit_tests ;;
  *) echo "cmake stub: unexpected $*" >&2; exit 1 ;;
esac
STUB
  cat > "$STUB_DIR/gcov" <<'STUB'
#!/usr/bin/env bash
[ "$1" = -n ] || { echo "gcov stub: expected -n" >&2; exit 1; }
echo "File '$PWD/src/app.c'"; echo "Lines executed:90.00% of 200"
echo "File '/usr/include/x86_64-linux-gnu/bits/stdio2.h'"; echo "Lines executed:10.00% of 1000"
echo "File '$PWD/src/main.c'"; echo "Lines executed:50.00% of 40"
STUB
  chmod +x "$STUB_DIR/cmake" "$STUB_DIR/gcov"
  run bash "$R" measure c "$SANDBOX/p"
  # (180 + 20) / (200 + 40)
  [ "$status" -eq 0 ] && [ "$output" = "83.33" ] || { echo "$output"; return 1; }
}

@test "c: a coverage build that fails is a BROKEN ratchet, never a figure (B268)" {
  mkdir -p "$SANDBOX/p/src"
  printf '#!/usr/bin/env bash\ncase "$*" in --build*) exit 1 ;; esac\n' > "$STUB_DIR/cmake"
  printf '#!/usr/bin/env bash\necho "File '"'"'$PWD/src/a.c'"'"'"; echo "Lines executed:100.00%% of 9"\n' > "$STUB_DIR/gcov"
  chmod +x "$STUB_DIR/cmake" "$STUB_DIR/gcov"
  run bash "$R" measure c "$SANDBOX/p"
  [ "$status" -eq 2 ] && [[ "$output" == *"RATCHET BROKEN"* ]] || { echo "$output"; return 1; }
}

@test "ada: gcov's executed lines over the service's own src/*.adb, summed, are the figure (B268)" {
  mkdir -p "$SANDBOX/p/src" "$SANDBOX/p/bin"
  : > "$SANDBOX/p/src/golden-app.adb"; : > "$SANDBOX/p/src/server.adb"; : > "$SANDBOX/p/src/golden-app.ads"
  # the build must be the instrumented one (GOLDEN_COVERAGE=yes); gcov comes from the Alire toolchain (alr exec), so it
  # matches the compiler; runtime units gcov also reports (a-convec.adb) are not the service's
  cat > "$STUB_DIR/alr" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *"build"*) [ "${GOLDEN_COVERAGE:-}" = yes ] || { echo "alr stub: not a coverage build" >&2; exit 1; }
             printf '#!/bin/sh\nexit 0\n' > bin/test_runner; chmod +x bin/test_runner ;;
  "-n exec -- gcov -n -o obj src/golden-app.adb src/server.adb")
    # gcov names each file by its absolute path (observed: GNAT 14.2's gcov)
    echo "File '$PWD/src/golden-app.adb'"; echo "Lines executed:90.00% of 200"
    echo "File '$PWD/src/golden-app.ads'"; echo "Lines executed:100.00% of 3"
    echo "File '/opt/gnat/adainclude/a-convec.adb'"; echo "Lines executed:10.00% of 1000"
    echo "File '$PWD/src/server.adb'"; echo "Lines executed:50.00% of 40" ;;
  *"exec"*) echo "alr stub: unexpected $*" >&2; exit 1 ;;
esac
STUB
  chmod +x "$STUB_DIR/alr"
  run bash "$R" measure ada "$SANDBOX/p"
  # (180 + 20) / (200 + 40)
  [ "$status" -eq 0 ] && [ "$output" = "83.33" ] || { echo "$output"; return 1; }
}

@test "ada: a build that fails is a BROKEN ratchet, never a figure (B268)" {
  mkdir -p "$SANDBOX/p/src"
  : > "$SANDBOX/p/src/server.adb"
  printf '#!/usr/bin/env bash\ncase "$*" in *build*) exit 1 ;; *) echo "File '"'"'src/server.adb'"'"'"; echo "Lines executed:100.00%% of 9" ;; esac\n' > "$STUB_DIR/alr"
  chmod +x "$STUB_DIR/alr"
  run bash "$R" measure ada "$SANDBOX/p"
  [ "$status" -eq 2 ] && [[ "$output" == *"RATCHET BROKEN"* ]] || { echo "$output"; return 1; }
}

@test "haskell: hpc's expressions over the library, from the contract suite's tix, is the figure (B268)" {
  mkdir -p "$SANDBOX/p"
  # the layout cabal 3.14 writes for `cabal test contract --enable-coverage` (observed), and hpc report's own lines
  cat > "$STUB_DIR/cabal" <<'STUB'
#!/usr/bin/env bash
d=dist-newstyle/build/x86_64-linux/ghc-9.8.4/p-0.1.0
mkdir -p "$d/t/contract/hpc/vanilla/tix" "$d/build/extra-compilation-artifacts/hpc/vanilla/mix/p-0.1.0-inplace"
: > "$d/t/contract/hpc/vanilla/tix/contract.tix"
STUB
  cat > "$STUB_DIR/hpc" <<'STUB'
#!/usr/bin/env bash
case "$*" in *"--exclude=Main"*) ;; *) echo "hpc: can not find p-0.1.0-inplace-contract/Main" >&2; exit 1 ;; esac
printf ' 77%% expressions used (1008/1293)\n 55%% boolean coverage (10/18)\n 80%% top-level declarations used (69/86)\n'
STUB
  chmod +x "$STUB_DIR/cabal" "$STUB_DIR/hpc"
  run bash "$R" measure haskell "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "77.96" ] || { echo "$output"; return 1; }
}

@test "haskell: a tix left by an earlier run is never read as this run's (B268)" {
  d="$SANDBOX/p/dist-newstyle/build/x86_64-linux/ghc-9.8.4/p-0.1.0"
  mkdir -p "$d/t/contract/hpc/vanilla/tix" "$d/build/extra-compilation-artifacts/hpc/vanilla/mix"
  : > "$d/t/contract/hpc/vanilla/tix/contract.tix"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB_DIR/cabal"
  printf '#!/usr/bin/env bash\necho " 99%% expressions used (99/100)"\n' > "$STUB_DIR/hpc"
  chmod +x "$STUB_DIR/cabal" "$STUB_DIR/hpc"
  run bash "$R" measure haskell "$SANDBOX/p"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"RATCHET BROKEN"* ]] || { echo "$output"; return 1; }
}

@test "a tool that wrote no report is a BROKEN ratchet (2), never 0% (B266)" {
  mkdir -p "$SANDBOX/p"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB_DIR/bundle"; chmod +x "$STUB_DIR/bundle"
  run bash "$R" measure ruby "$SANDBOX/p"
  [ "$status" -eq 2 ]
  [[ "$output" == *"RATCHET BROKEN"*"ruby"* ]] || { echo "$output"; return 1; }
}

# ── B270: the mobile clients. Flutter's own `flutter test --coverage` lcov; React Native's jest, as react's. ─────────

@test "flutter: flutter test --coverage's lcov, LH over LF summed, is the figure (B270)" {
  mkdir -p "$SANDBOX/p"
  # writes lcov.info at --coverage-path, as Flutter 3.44's `flutter test --coverage` does
  cat > "$STUB_DIR/flutter" <<'STUB'
#!/usr/bin/env bash
out=""; while [ $# -gt 0 ]; do case "$1" in --coverage-path) out="$2" ;; esac; shift; done
[ -n "$out" ] || exit 64
printf 'SF:lib/api.dart\nDA:1,1\nLF:60\nLH:60\nend_of_record\nSF:lib/screens.dart\nLF:40\nLH:30\nend_of_record\n' > "$out"
STUB
  chmod +x "$STUB_DIR/flutter"
  run bash "$R" measure flutter "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "90.00" ] || { echo "$output"; return 1; }
}

@test "flutter: a run that wrote no lcov is a BROKEN ratchet, never a stale report read (B270)" {
  mkdir -p "$SANDBOX/p/coverage"
  printf 'LF:10\nLH:10\n' > "$SANDBOX/p/coverage/lcov.info"   # an earlier run's report, never read
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB_DIR/flutter"
  chmod +x "$STUB_DIR/flutter"
  run bash "$R" measure flutter "$SANDBOX/p"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"RATCHET BROKEN"* ]] || { echo "$output"; return 1; }
}

@test "react-native: jest's All files statements figure, as react's (B270)" {
  mkdir -p "$SANDBOX/p"
  printf '{"scripts":{"test":"jest"}}\n' > "$SANDBOX/p/package.json"
  cat > "$STUB_DIR/npm" <<'STUB'
#!/usr/bin/env bash
printf -- '---------|---------|----------|---------|---------|\nFile     | %% Stmts | %% Branch | %% Funcs | %% Lines |\n---------|---------|----------|---------|---------|\nAll files |   97.5 |    94.23 |     100 |     100 |\n'
STUB
  chmod +x "$STUB_DIR/npm"
  # cov_node asks node whether package.json has a test script (the bats image has no node); yes
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB_DIR/node"
  chmod +x "$STUB_DIR/node"
  run bash "$R" measure react-native "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "97.5" ] || { echo "$output"; return 1; }
}

# ── B163 close-out: the JVM paths outside Java. Each stub writes what its real tool wrote in the lane image
#    (observed 2026-12-04): Gradle's jacoco plugin CSV, JaCoCo's CLI CSV, cloverage's lcov. ─────────────────────────

@test "kotlin, scala and clojure now have coverage extractors (B163)" {
  local lang
  for lang in kotlin scala clojure; do
    run bash "$R" --supports "$lang"
    [ "$status" -eq 0 ] || { echo "no coverage extractor for $lang"; return 1; }
  done
}

@test "kotlin: JaCoCo through an init script; the CSV's INSTRUCTION counters, as java's (B163)" {
  mkdir -p "$SANDBOX/p"
  # writes the report only when handed the jacoco init script, as Gradle 8.10 with the built-in plugin does
  cat > "$STUB_DIR/gradle" <<'STUB'
#!/usr/bin/env bash
init=""; while [ $# -gt 0 ]; do [ "$1" = "--init-script" ] && init="$2"; shift; done
[ -f "$init" ] && grep -q "toolVersion = '0.8.16'" "$init" || exit 64
mkdir -p build/reports/jacoco/test
printf 'GROUP,PACKAGE,CLASS,INSTRUCTION_MISSED,INSTRUCTION_COVERED,BRANCH_MISSED,BRANCH_COVERED,LINE_MISSED,LINE_COVERED\ng,a,A,30,70,0,0,3,7\ng,b,B,20,30,0,0,2,3\n' > build/reports/jacoco/test/jacocoTestReport.csv
STUB
  chmod +x "$STUB_DIR/gradle"
  run bash "$R" measure kotlin "$SANDBOX/p"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "66.7" ] || { echo "$output"; return 1; }
}

@test "kotlin: an earlier run's report is never read; no fresh report is a BROKEN ratchet (B163)" {
  mkdir -p "$SANDBOX/p/build/reports/jacoco/test"
  printf 'GROUP,PACKAGE,CLASS,INSTRUCTION_MISSED,INSTRUCTION_COVERED\ng,a,A,0,100\n' > "$SANDBOX/p/build/reports/jacoco/test/jacocoTestReport.csv"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB_DIR/gradle"
  chmod +x "$STUB_DIR/gradle"
  run bash "$R" measure kotlin "$SANDBOX/p"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"RATCHET BROKEN"* ]] || { echo "$output"; return 1; }
}

@test "scala: the JaCoCo agent on sbt over the project's own packages, then JaCoCo's CLI CSV (B163)" {
  # the shared integration module is Java (src/main/java), compiled into the same project
  mkdir -p "$SANDBOX/p/src/main/scala" "$SANDBOX/p/src/main/java" "$SANDBOX/jacoco"
  printf 'package golden\n' > "$SANDBOX/p/src/main/scala/A.scala"
  printf 'package lab.weyland.golden.shared;\n' > "$SANDBOX/p/src/main/java/B.java"
  : > "$SANDBOX/jacoco/org.jacoco.agent-0.8.16-runtime.jar"; : > "$SANDBOX/jacoco/org.jacoco.cli-0.8.16-nodeps.jar"
  # sbt: the agent must be on its JVM, covering both top-level packages; it compiles and writes the exec file
  cat > "$STUB_DIR/sbt" <<'STUB'
#!/usr/bin/env bash
agent=""; for a in "$@"; do case "$a" in -J-javaagent:*) agent="$a" ;; esac; done
[[ "$agent" == *"org.jacoco.agent-0.8.16-runtime.jar="* && "$agent" == *"includes=golden.*:lab.*"* ]] || { echo "bad agent: $agent" >&2; exit 64; }
dest="${agent#*destfile=}"; dest="${dest%%,*}"
mkdir -p target/scala-3.3.4/classes && : > "$dest"
STUB
  cat > "$STUB_DIR/java" <<'STUB'
#!/usr/bin/env bash
csv=""; while [ $# -gt 0 ]; do [ "$1" = "--csv" ] && csv="$2"; shift; done
printf 'GROUP,PACKAGE,CLASS,INSTRUCTION_MISSED,INSTRUCTION_COVERED\nJaCoCo Coverage Report,golden,A,10,30\nJaCoCo Coverage Report,lab.weyland.golden.shared,B,10,0\n' > "$csv"
STUB
  chmod +x "$STUB_DIR/sbt" "$STUB_DIR/java"
  JACOCO_DIR="$SANDBOX/jacoco" run bash "$R" measure scala "$SANDBOX/p"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "60.0" ] || { echo "$output"; return 1; }
}

@test "scala: a JaCoCo jar whose SHA-1 does not match Maven Central's is refused, never used (B163)" {
  mkdir -p "$SANDBOX/p/src/main/scala"
  printf 'package golden\n' > "$SANDBOX/p/src/main/scala/A.scala"
  # curl: every jar downloads, but its published .sha1 names other bytes
  cat > "$STUB_DIR/curl" <<'STUB'
#!/usr/bin/env bash
out=""; url=""; while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift ;; http*) url="$1" ;; esac; shift; done
if [[ "$url" == *.sha1 ]]; then printf '0000000000000000000000000000000000000000\n'; else printf 'jar bytes' > "$out"; fi
STUB
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB_DIR/sbt"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB_DIR/java"
  chmod +x "$STUB_DIR/curl" "$STUB_DIR/sbt" "$STUB_DIR/java"
  JACOCO_DIR="$SANDBOX/jacoco" run bash "$R" measure scala "$SANDBOX/p"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"SHA-1"* ]] || { echo "$output"; return 1; }
  [ ! -s "$SANDBOX/jacoco/org.jacoco.agent-0.8.16-runtime.jar" ] || { echo "the mismatched jar was kept"; return 1; }
}

@test "clojure: cloverage's lcov under the project's default test selector, LH over LF (B163)" {
  mkdir -p "$SANDBOX/p"
  # lein cloverage writes lcov.info into --output, and only runs when the selector keeps the selfcheck out
  cat > "$STUB_DIR/lein" <<'STUB'
#!/usr/bin/env bash
[ "$1" = cloverage ] || exit 64
out=""; sel=""; while [ $# -gt 0 ]; do case "$1" in --output) out="$2"; shift ;; --selector) sel="$2"; shift ;; esac; shift; done
[ "$sel" = ":default" ] || { echo "no selector" >&2; exit 64; }
mkdir -p "$out"
printf 'SF:src/golden/v2.clj\nLF:100\nLH:84\nend_of_record\nSF:src/golden/core.clj\nLF:68\nLH:57\nend_of_record\n' > "$out/lcov.info"
STUB
  chmod +x "$STUB_DIR/lein"
  run bash "$R" measure clojure "$SANDBOX/p"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = "83.93" ] || { echo "$output"; return 1; }
}

@test "clojure: lein without the cloverage plugin is a BROKEN ratchet, not a skip (B163)" {
  mkdir -p "$SANDBOX/p"
  printf '#!/usr/bin/env bash\necho "'"'"'cloverage'"'"' is not a task. See '"'"'lein help'"'"'." >&2\nexit 1\n' > "$STUB_DIR/lein"
  chmod +x "$STUB_DIR/lein"
  run bash "$R" measure clojure "$SANDBOX/p"
  [ "$status" -eq 2 ] || { echo "$output"; return 1; }
  [[ "$output" == *"RATCHET BROKEN"* ]] || { echo "$output"; return 1; }
}
