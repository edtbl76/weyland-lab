#!/usr/bin/env bats
# B273 — scripts/check-dr-catalog.py, the repo guard for docs/dr.md's catalog.
#
# Every catalog row must say whether its APPLICATION has been proven to run on restored state, not only whether the
# data restored: a dated result, `N/A — <reason>`, or `GAP` tied to the issue that will close it. Exit codes are the
# contract: 0 valid · 1 a real defect (named by row) · 2 could not run (no catalog, no column, no rows is never a
# pass). Each test asserts the reason in the output, not just the status.

setup() {
  load helper
  GUARD="$REPO_ROOT/scripts/check-dr-catalog.py"
  T="$(mktemp -d)"
  export DR_DOC="$T/dr.md"
}

teardown() {
  rm -rf "$T"
}

HEADER='| System | Data | Last restore test | App-level restore |'
SEP='|---|---|---|---|'

# catalog <row>... — a dr.md fixture whose Catalog table holds these rows
catalog() {
  printf '%s\n' "# DR" "" "## Catalog" "" "$HEADER" "$SEP" "$@" "" "## Blast radius" "" "| a | b |" "|---|---|" "| x | y |" >"$DR_DOC"
}

@test "the real catalog is valid" {
  unset DR_DOC
  run python3 "$GUARD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"check-dr-catalog: OK"* ]]
}

@test "a dated result, an N/A with a reason and a GAP with an issue id all pass" {
  catalog '| **Dify** | db | 2026-12-11 | **2026-12-11** — REHEARSAL OK credentials=2 |' \
          '| **Slack** | none | N/A | N/A — rebuildable SaaS, recorded in runbooks/slack.md |' \
          '| **Keycloak** | db | 2026-11-09 | **GAP** (EMA-380) |'
  run python3 "$GUARD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"check-dr-catalog: OK rows=3 gaps=1"* ]]
}

@test "an empty app-level cell fails and names the row" {
  catalog '| **Dify** | db | 2026-12-11 | |'
  run python3 "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Dify"*"empty"* ]]
}

@test "a GAP without an issue id fails" {
  catalog '| **Keycloak** | db | 2026-11-09 | GAP |'
  run python3 "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Keycloak"*"GAP needs an issue id"* ]]
}

@test "an N/A without a reason fails" {
  catalog '| **Slack** | none | N/A | N/A |'
  run python3 "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Slack"*"N/A needs a reason"* ]]
}

@test "a value that is not a date, N/A or GAP fails" {
  catalog '| **Bifrost** | db | 2026-10-22 | done, looked fine |'
  run python3 "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Bifrost"*"must start with a date"* ]]
}

@test "a row with the wrong number of cells fails" {
  catalog '| **Bifrost** | db | **2026-10-22** — ok |'
  run python3 "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"Bifrost"*"3 cells, expected 4"* ]]
}

@test "--no-gaps fails on any GAP (the close-out check)" {
  catalog '| **Keycloak** | db | 2026-11-09 | **GAP** (EMA-380) |'
  run python3 "$GUARD" --no-gaps
  [ "$status" -eq 1 ]
  [[ "$output" == *"Keycloak"*"still a GAP"* ]]
}

@test "a catalog without the App-level restore column could not run" {
  printf '%s\n' "## Catalog" "" "| System | Data |" "|---|---|" "| **Dify** | db |" >"$DR_DOC"
  run python3 "$GUARD"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no 'App-level restore' column"* ]]
}

@test "a file with no Catalog section could not run" {
  printf '%s\n' "# DR" "" "nothing here" >"$DR_DOC"
  run python3 "$GUARD"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no '## Catalog' table"* ]]
}

@test "a catalog with a header but no rows could not run" {
  catalog
  run python3 "$GUARD"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no rows"* ]]
}

@test "a missing file could not run" {
  export DR_DOC="$T/absent.md"
  run python3 "$GUARD"
  [ "$status" -eq 2 ]
  [[ "$output" == *"cannot read"* ]]
}
