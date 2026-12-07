#!/usr/bin/env bash
# check-ci-image-pins.sh — repo guard: every image a Woodpecker step or service runs is immutable (2026-12-07).
#
# WHY THIS EXISTS: nightly CI #803 failed with no commit behind it. `koalaman/shellcheck-alpine:stable` had moved to
# version 0.12.0 (released 2026-12-03, inside the 14-day rule nobody had applied to it), which flags `state=timeout`
# as SC2209. The local gates ran the cached 0.11.0 and passed: CI and local disagreed about the same tree. 41 CI images
# had no digest, and about half floated (`:latest`, `:stable`, `node:24`), so any gate's verdict could change overnight
# and a version nobody approved could run in CI.
#
# THE RULE, per `image:` line in .woodpecker/*.yml (comments skipped):
#   - a digest: `@sha256:` + 64 hex. The digest is what makes the image immutable.
#   - a version tag beside it, so a person can review a bump (`alpine:3.20.3@sha256:…`); a bare digest fails.
#   - the tag is not a floating word, alone or inside a compound tag (`latest`, `latest-alpine`, `stable`, `edge`,
#     `main`, `master`, `nightly`, `rolling`, `current`).
# NOT CHECKED: whether the digest belongs to the tag (that needs the registry; this guard is file-only), and how
# specific a version is (`node:24.11.1` vs `node:24` with a digest) — the bump runbook covers choosing one.
#
# Usage: bash scripts/check-ci-image-pins.sh        SCAN_ROOT overrides the repo root (tests).
# Exit:  0 all pinned · 1 unpinned image(s), each as file:line + reason · 2 could not run (no python3, nothing scanned)
# Runbook: docs/runbooks/woodpecker.md § CI image pins.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCAN_ROOT="${SCAN_ROOT:-$REPO_ROOT}"

command -v python3 >/dev/null || { echo "check-ci-image-pins: python3 not found" >&2; exit 2; }

python3 - "$SCAN_ROOT" <<'PY'
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
files = sorted((root / ".woodpecker").glob("*.yml")) if (root / ".woodpecker").is_dir() else []
if not files:
    print(f"check-ci-image-pins: no .woodpecker/*.yml under {root} — nothing to check")
    sys.exit(2)

IMAGE = re.compile(r"^\s*-?\s*image:\s*['\"]?([^\s'\"#]+)")
DIGEST = re.compile(r"@sha256:[0-9a-f]{64}$")
FLOATING = {"latest", "stable", "edge", "main", "master", "nightly", "rolling", "current"}


def problem(ref):
    name, at, digest = ref.partition("@")
    if not at or not DIGEST.search("@" + digest):
        return "no digest (pin it: <image>:<version>@sha256:<digest>)"
    last = name.rsplit("/", 1)[-1]          # a registry host:port lives before the last '/', never a tag
    if ":" not in last:
        return "no version tag beside the digest (nobody can review a bare digest)"
    tag = last.split(":", 1)[1]
    if FLOATING & set(re.split(r"[-._]", tag.lower())):
        return f"floating tag '{tag}' (name the exact version the digest is)"
    return None


checked, bad = 0, []
for f in files:
    for n, line in enumerate(f.read_text().splitlines(), 1):
        if line.lstrip().startswith("#"):
            continue
        m = IMAGE.match(line)
        if not m:
            continue
        checked += 1
        why = problem(m.group(1))
        if why:
            bad.append(f"{f.relative_to(root)}:{n}: {m.group(1)} — {why}")

if checked == 0:
    print(f"check-ci-image-pins: {len(files)} workflow file(s) but no image line — nothing checked")
    sys.exit(2)
if bad:
    print(f"check-ci-image-pins: FAIL — {len(bad)} of {checked} CI image(s) not pinned:")
    print("\n".join("  " + b for b in bad))
    print("Fix: docs/runbooks/woodpecker.md § CI image pins.")
    sys.exit(1)
print(f"check-ci-image-pins: OK — {checked} image(s) in {len(files)} workflow file(s), each a version tag + digest")
PY
