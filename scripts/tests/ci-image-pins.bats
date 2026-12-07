#!/usr/bin/env bats
# CI image pins (2026-12-07) — every image a Woodpecker step or service runs is immutable: a version tag AND a digest.
#
# WHY THIS EXISTS: nightly CI #803 failed with no commit behind it. `koalaman/shellcheck-alpine:stable` had moved to
# shellcheck 0.12.0 (released 2026-12-03, four days earlier, inside the 14-day rule), which flags `state=timeout` as
# SC2209. The local gates still ran the cached 0.11.0 and passed, so the two disagreed about the same tree. 41 CI images
# floated or had no digest (`:latest`, `:stable`, `node:24`, ...): any of them could change a gate's verdict overnight.
# The guard fails a CI image without a `@sha256:` digest, or whose tag is a floating word, and names file:line.

setup() {
  load helper
  GUARD="$REPO_ROOT/scripts/check-ci-image-pins.sh"
  ROOT="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$ROOT/.woodpecker"
  D="sha256:$(printf 'a%.0s' $(seq 1 64))"
}

@test "the guard exists" {
  [ -f "$GUARD" ]
}

@test "pinned step and service images pass and the guard says how much it checked" {
  printf 'steps:\n  - name: a\n    image: alpine:3.20.3@%s\nservices:\n  - name: db\n    image: postgres:17.6-alpine@%s\n' "$D" "$D" \
    >"$ROOT/.woodpecker/one.yml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"OK"* ]]
  [[ "$output" == *"2 image(s)"* ]]
}

@test "an image with a version but no digest fails, naming file:line and the reason" {
  printf 'steps:\n  - name: a\n    image: alpine:3.20.3\n' >"$ROOT/.woodpecker/one.yml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *".woodpecker/one.yml:3"* ]]
  [[ "$output" == *"no digest"* ]]
}

@test "a floating tag fails even with a digest (the label must say what is pinned)" {
  printf 'steps:\n  - name: a\n    image: koalaman/shellcheck-alpine:stable@%s\n' "$D" >"$ROOT/.woodpecker/one.yml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"floating tag 'stable'"* ]]
}

@test "a floating word inside a compound tag fails (latest-alpine)" {
  printf 'steps:\n  - name: a\n    image: ghcr.io/yannh/kubeconform:latest-alpine@%s\n' "$D" >"$ROOT/.woodpecker/one.yml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"floating tag 'latest-alpine'"* ]]
}

@test "a digest with no tag fails (nobody can review a bare digest)" {
  printf 'steps:\n  - name: a\n    image: alpine@%s\n' "$D" >"$ROOT/.woodpecker/one.yml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no version tag"* ]]
}

@test "a malformed digest fails" {
  printf 'steps:\n  - name: a\n    image: alpine:3.20.3@sha256:abc123\n' >"$ROOT/.woodpecker/one.yml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no digest"* ]]
}

@test "a registry host with a port is not mistaken for a tag" {
  printf 'steps:\n  - name: a\n    image: registry.weyland.lab:5000/tool:1.2.3@%s\n' "$D" >"$ROOT/.woodpecker/one.yml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 0 ]
}

@test "commented-out image lines are not checked" {
  printf 'steps:\n  - name: a\n    # image: alpine:latest (old)\n    image: alpine:3.20.3@%s\n' "$D" >"$ROOT/.woodpecker/one.yml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 0 ]
}

@test "every failing image is reported, not only the first" {
  printf 'steps:\n  - name: a\n    image: alpine:latest\n  - name: b\n    image: node:24\n' >"$ROOT/.woodpecker/one.yml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"one.yml:3"* ]]
  [[ "$output" == *"one.yml:5"* ]]
}

@test "no workflow files at all is a failure to run, not a pass (fail closed)" {
  rm -rf "$ROOT/.woodpecker"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no .woodpecker/*.yml"* ]]
}

@test "workflow files with no image at all is a failure to run, not a pass" {
  printf 'steps:\n  - name: a\n    commands: [true]\n' >"$ROOT/.woodpecker/one.yml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no image"* ]]
}

@test "the repo's own CI passes (every image pinned)" {
  run bash "$GUARD"
  [ "$status" -eq 0 ]
}
