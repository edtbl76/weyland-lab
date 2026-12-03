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

@test "swift: the codecov JSON's own Sources/ files are the figure, never its dependency-wide totals (B268)" {
  mkdir -p "$SANDBOX/p"
  # SwiftPM's JSON totals cover every dependency (observed: 6.83% over 2695 files); the service is its Sources/ files
  cat > "$STUB_DIR/swift" <<'STUB'
#!/usr/bin/env bash
json="$PWD/.build/codecov/p.json"
case "$*" in
  "test --show-codecov-path") echo "$json" ;;
  "test --enable-code-coverage") mkdir -p "$(dirname "$json")"
    printf '{"data":[{"totals":{"lines":{"count":1000,"covered":68}},"files":[%s,%s,%s]}]}' \
      '{"filename":"/p/Sources/App/App.swift","summary":{"lines":{"count":300,"covered":290}}}' \
      '{"filename":"/p/Sources/App/Http.swift","summary":{"lines":{"count":69,"covered":67}}}' \
      '{"filename":"/p/.build/checkouts/vapor/Sources/Vapor/X.swift","summary":{"lines":{"count":631,"covered":0}}}' > "$json" ;;
esac
STUB
  chmod +x "$STUB_DIR/swift"
  run bash "$R" measure swift "$SANDBOX/p"
  [ "$status" -eq 0 ] && [ "$output" = "96.75" ] || { echo "$output"; return 1; }
}

@test "swift: a codecov JSON left by an earlier run is never read as this run's (B268)" {
  mkdir -p "$SANDBOX/p/.build/codecov"
  printf '{"data":[{"files":[{"filename":"/p/Sources/A.swift","summary":{"lines":{"count":10,"covered":10}}}]}]}' \
    > "$SANDBOX/p/.build/codecov/p.json"
  cat > "$STUB_DIR/swift" <<'STUB'
#!/usr/bin/env bash
case "$*" in "test --show-codecov-path") echo "$PWD/.build/codecov/p.json" ;; *) exit 1 ;; esac
STUB
  chmod +x "$STUB_DIR/swift"
  run bash "$R" measure swift "$SANDBOX/p"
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
