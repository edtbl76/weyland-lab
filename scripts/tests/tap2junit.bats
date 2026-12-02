#!/usr/bin/env bats
# scripts/ci/tap2junit.pl — runs TAP test files with Perl's core TAP::Parser and writes a JUnit report (B268: the long
# tail's integration tier needs a report, and TAP::Formatter::JUnit is not a dependency the lab carries). Fail closed:
# a failing test is exit 1, and a file with no tests, a bad plan or a crash is never a pass.

setup() {
  T2J="$BATS_TEST_DIRNAME/../ci/tap2junit.pl"
  SANDBOX="$(mktemp -d)"
  command -v perl >/dev/null || apk add -q perl >/dev/null 2>&1
}
teardown() { rm -rf "$SANDBOX"; }

tap() { printf '#!/usr/bin/env perl\nprint <<"TAP";\n%s\nTAP\n' "$2" > "$SANDBOX/$1"; }

@test "each TAP test is a JUnit testcase, and a passing run is exit 0" {
  tap a.t $'1..2\nok 1 - stores an item\nok 2 - reads it back'
  run perl "$T2J" "$SANDBOX/report.xml" "$SANDBOX/a.t"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(grep -o '<testcase ' "$SANDBOX/report.xml" | wc -l)" -eq 2 ]
  grep -q 'name="stores an item"' "$SANDBOX/report.xml"
  grep -q '<testsuite name="a.t" tests="2" failures="0"' "$SANDBOX/report.xml"
}

@test "a failing TAP test is exit 1 and a <failure>, named" {
  tap a.t $'1..2\nok 1 - fine\nnot ok 2 - the race'
  run perl "$T2J" "$SANDBOX/report.xml" "$SANDBOX/a.t"
  [ "$status" -eq 1 ]
  grep -q '<testcase classname="a.t" name="the race"><failure' "$SANDBOX/report.xml"
  grep -q 'failures="1"' "$SANDBOX/report.xml"
}

@test "a file with no tests, a wrong plan or a crash verified nothing: exit 1, never a pass" {
  tap empty.t ''
  run perl "$T2J" "$SANDBOX/report.xml" "$SANDBOX/empty.t"
  [ "$status" -eq 1 ] && [[ "$output" == *"empty.t"* ]]
  tap short.t $'1..3\nok 1 - only one'
  run perl "$T2J" "$SANDBOX/report.xml" "$SANDBOX/short.t"
  [ "$status" -eq 1 ] && [[ "$output" == *"short.t"* ]]
  printf '#!/usr/bin/env perl\nprint "1..1\\nok 1\\n"; exit 3;\n' > "$SANDBOX/crash.t"
  run perl "$T2J" "$SANDBOX/report.xml" "$SANDBOX/crash.t"
  [ "$status" -eq 1 ] && [[ "$output" == *"crash.t"* ]]
}

@test "no test file at all is exit 2" {
  run perl "$T2J" "$SANDBOX/report.xml"
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: tap2junit.pl"* ]]   # the reason, not just the status: perl also exits 2 for a missing script
}

@test "TAP_EXEC runs each file with another interpreter (B268: Lua's tests run under resty)" {
  printf '#!/bin/sh\n# a stand-in interpreter that prints TAP whatever the file says\necho "1..1"; echo "ok 1 - ran under $(basename "$0") $1"\n' > "$SANDBOX/fake-resty"
  chmod +x "$SANDBOX/fake-resty"
  : > "$SANDBOX/items.lua"
  TAP_EXEC="$SANDBOX/fake-resty -I lua" run perl "$T2J" "$SANDBOX/report.xml" "$SANDBOX/items.lua"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'name="ran under fake-resty -I"' "$SANDBOX/report.xml" || { cat "$SANDBOX/report.xml"; return 1; }
}
