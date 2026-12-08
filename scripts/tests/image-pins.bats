#!/usr/bin/env bats
# Image pins (2026-12-07) — every image the lab builds from or runs is immutable: a version tag AND a digest.
#
# WHY THIS EXISTS: nightly CI #803 failed with no commit behind it. `koalaman/shellcheck-alpine:stable` had moved to
# version 0.12.0 (four days old, inside the 14-day rule), which flags `state=timeout` as SC2209, while the local gates
# still ran the cached 0.11.0 and passed. CI was pinned first; the same floating tags were in Dockerfiles (`FROM
# python:3.12-slim`) and cluster manifests (CronJobs on `alpine:latest`, core Postgres on `pgvector:pg16`), where two
# nodes were found running two different builds of one CronJob's image. The guard covers all four surfaces:
# Woodpecker steps, Dockerfile FROM / COPY --from, manifest `image:` lines, and Helm `repository` + `tag` pairs.
# Exceptions live in image-pin-exemptions.yaml, each with a reason; the lab's own registry is trusted for `git-<sha>`
# and exact-version tags (ship-images.sh writes them and nothing re-pushes them).

setup() {
  load helper
  GUARD="$REPO_ROOT/scripts/check-image-pins.sh"
  ROOT="$BATS_TEST_TMPDIR/repo"
  mkdir -p "$ROOT/.woodpecker" "$ROOT/k8s/app" "$ROOT/svc"
  D="sha256:$(printf 'a%.0s' $(seq 1 64))"
  printf 'steps:\n  - name: a\n    image: alpine:3.20.3@%s\n' "$D" >"$ROOT/.woodpecker/one.yml"
}

@test "the guard exists" {
  [ -f "$GUARD" ]
}

# --- the rule itself (carried over from the CI-only guard) -------------------------------------------------------
@test "pinned step and service images pass and the guard says how much it checked" {
  printf 'services:\n  - name: db\n    image: postgres:17.6-alpine@%s\n' "$D" >>"$ROOT/.woodpecker/one.yml"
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
  printf 'steps:\n  - name: a\n    image: registry.example:5000/tool:1.2.3@%s\n' "$D" >"$ROOT/.woodpecker/one.yml"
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

@test "a tree with no image anywhere is a failure to run, not a pass (fail closed)" {
  rm -rf "$ROOT/.woodpecker"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no image"* ]]
}

# --- the surfaces beyond CI ----------------------------------------------------------------------------------------
@test "a manifest image without a digest fails" {
  printf 'spec:\n  containers:\n    - name: c\n      image: alpine:latest\n' >"$ROOT/k8s/app/cron.yaml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"k8s/app/cron.yaml:4"* ]]
}

@test "a Dockerfile FROM without a digest fails; a pinned one passes" {
  printf 'FROM python:3.12-slim AS build\nRUN true\n' >"$ROOT/svc/Dockerfile"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"svc/Dockerfile:1"* ]]
  printf 'FROM python:3.12.16-slim@%s AS build\nRUN true\n' "$D" >"$ROOT/svc/Dockerfile"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 0 ]
}

@test "a Dockerfile's own build stages, scratch and ARG-built refs are not images to pin" {
  printf 'ARG BASE=x\nFROM golang:1.26.11@%s AS build\nFROM scratch\nCOPY --from=build /a /a\nFROM ${BASE}\n' "$D" \
    >"$ROOT/svc/Dockerfile"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 0 ]
}

@test "COPY --from an external image needs a pin too" {
  printf 'FROM alpine:3.20.3@%s\nCOPY --from=ghcr.io/astral-sh/uv:latest /uv /bin/uv\n' "$D" >"$ROOT/svc/Dockerfile"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"svc/Dockerfile:2"* ]]
}

@test "the lab's own registry passes with a git-sha or exact-version tag, and fails on a floating one" {
  printf 'containers:\n  - image: registry.weyland.lab/weyland-guard:git-1a2b3c4d\n  - image: registry.weyland.lab/dify-api:1.18.0\n' \
    >"$ROOT/k8s/app/own.yaml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 0 ]
  printf 'containers:\n  - image: registry.weyland.lab/weyland-superset:v4\n' >"$ROOT/k8s/app/own.yaml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"own registry"* ]]
}

@test "a Helm values repository+tag pair is checked as one image" {
  printf 'image:\n  repository: nginx\n  tag: 1.27-alpine\n' >"$ROOT/k8s/app/values.yaml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"k8s/app/values.yaml"* ]]
  [[ "$output" == *"nginx:1.27-alpine"* ]]
  printf 'image:\n  repository: nginx\n  tag: 1.27.5-alpine@%s\n' "$D" >"$ROOT/k8s/app/values.yaml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 0 ]
}

@test "a values repository with no tag fails (the chart picks the version)" {
  printf 'image:\n  repository: lightdash/lightdash\n' >"$ROOT/k8s/app/values.yaml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"lightdash/lightdash"* ]]
}

# --- exemptions ------------------------------------------------------------------------------------------------------
@test "an exempted image passes and is counted as exempt" {
  printf 'containers:\n  - image: mb-import:local\n' >"$ROOT/k8s/app/job.yaml"
  printf 'exemptions:\n  - file: k8s/app/job.yaml\n    image: mb-import:local\n    reason: built on the node, never pushed\n' \
    >"$ROOT/image-pin-exemptions.yaml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 exempt"* ]]
}

@test "an exemption without a reason is rejected" {
  printf 'containers:\n  - image: mb-import:local\n' >"$ROOT/k8s/app/job.yaml"
  printf 'exemptions:\n  - file: k8s/app/job.yaml\n    image: mb-import:local\n' >"$ROOT/image-pin-exemptions.yaml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no reason"* ]]
}

@test "a stale exemption (the image is no longer there) fails, so the list cannot rot" {
  printf 'exemptions:\n  - file: k8s/app/gone.yaml\n    image: old:local\n    reason: was here once\n' \
    >"$ROOT/image-pin-exemptions.yaml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 1 ]
  [[ "$output" == *"stale exemption"* ]]
}

@test "docs are not scanned (they describe commands; they do not run images)" {
  mkdir -p "$ROOT/docs"
  printf 'image: alpine:latest\n' >"$ROOT/docs/example.yaml"
  SCAN_ROOT="$ROOT" run bash "$GUARD"
  [ "$status" -eq 0 ]
}

@test "the repo itself passes (every image pinned or exempt with a reason)" {
  run bash "$GUARD"
  [ "$status" -eq 0 ]
}
