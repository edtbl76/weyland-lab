#!/usr/bin/env bash
# check-image-pins.sh — repo guard: every image the lab builds from or runs is immutable (2026-12-07).
#
# WHY THIS EXISTS: nightly CI #803 failed with no commit behind it. `koalaman/shellcheck-alpine:stable` had moved to
# version 0.12.0 (released 2026-12-03, inside the 14-day rule nobody had applied to it), which flags `state=timeout`
# as SC2209, while the local gates ran the cached 0.11.0 and passed: CI and local disagreed about the same tree. The
# same floating tags were in Dockerfiles and cluster manifests, where two nodes ran two different builds of one
# CronJob's `python:3.12-alpine`. A floating image can change a gate's verdict or a workload's code with no commit.
#
# SURFACES: `.woodpecker/*.yml` steps and services; Dockerfile `FROM` and `COPY --from=<image>` (a Dockerfile's own
# stage names, `scratch` and `${ARG}`-built refs are skipped); `image:` lines in every other YAML file; and Helm values
# `repository:` + `tag:` (or `digest:`) pairs in files whose name contains "values". Not scanned: docs/, aidlc/,
# .claude/, vendored and build trees, and test fixtures (scripts/tests/).
#
# THE RULE, per image:
#   - a digest `@sha256:` + 64 hex AND a version tag beside it (a bare digest fails: nobody can review it), and the
#     tag is not a floating word, alone or inside a compound tag (`latest`, `latest-alpine`, `stable`, `edge`, `main`,
#     `master`, `nightly`, `rolling`, `current`);
#   - the lab's own registry (`registry.weyland.lab/`) needs no digest when the tag is `git-<sha>` (written by
#     ship-images.sh) or an exact version (`1.18.0`): nothing re-pushes those tags;
#   - or an entry in image-pin-exemptions.yaml (`file`, `image`, `reason`). An entry with no reason, or one that no
#     longer matches anything, fails: the list cannot rot.
# NOT CHECKED: whether a digest belongs to its tag (that needs the registry; this guard is file-only).
#
# Usage: bash scripts/check-image-pins.sh        SCAN_ROOT overrides the repo root (tests).
# Exit:  0 all pinned or exempt · 1 unpinned image(s) or a bad exemption, each named · 2 could not run (no python3 or
#        PyYAML, or no image found at all)
# Runbook: docs/runbooks/woodpecker.md § Image pins.
set -uo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCAN_ROOT="${SCAN_ROOT:-$REPO_ROOT}"

command -v python3 >/dev/null || { echo "check-image-pins: python3 not found" >&2; exit 2; }

python3 - "$SCAN_ROOT" <<'PY'
import os
import re
import sys

try:
    import yaml
except ImportError:
    print("check-image-pins: PyYAML not installed — cannot read image-pin-exemptions.yaml")
    sys.exit(2)

root = sys.argv[1]
SKIP_DIRS = {".git", "node_modules", "docs", "aidlc", ".claude", "site-techdocs", ".venv", "venv", "__pycache__",
             ".build", "vendor", "target", ".gradle", ".terraform"}
SKIP_PREFIXES = ("scripts/tests/",)
DIGEST = re.compile(r"@sha256:[0-9a-f]{64}$")
FLOATING = {"latest", "stable", "edge", "main", "master", "nightly", "rolling", "current"}
OWN = "registry.weyland.lab/"
IMAGE_LINE = re.compile(r"^\s*-?\s*image:\s*['\"]?([^\s'\"#]+)")
FROM_LINE = re.compile(r"^\s*FROM\s+(?:--platform=\S+\s+)?(\S+)(?:\s+AS\s+(\S+))?", re.I)
COPY_FROM = re.compile(r"^\s*COPY\s+.*--from=(\S+)", re.I)
REPO_KEY = re.compile(r"^(\s*)repository:\s*['\"]?([^\s'\"#]+)")


def tag_of(name):
    last = name.rsplit("/", 1)[-1]
    return last.split(":", 1)[1] if ":" in last else None


def problem(ref):
    name, at, digest = ref.partition("@")
    tag = tag_of(name)
    if ref.startswith(OWN) and not at:
        if tag and (re.fullmatch(r"git-[0-9a-f]{7,40}", tag) or
                    (re.search(r"\d+\.\d+", tag) and not FLOATING & set(re.split(r"[-._]", tag.lower())))):
            return None
        return f"own registry tag '{tag}' must be git-<sha> or an exact version (or add a digest)"
    if not at or not DIGEST.search("@" + digest):
        return "no digest (pin it: <image>:<version>@sha256:<digest>)"
    if not tag:
        return "no version tag beside the digest (nobody can review a bare digest)"
    if FLOATING & set(re.split(r"[-._]", tag.lower())):
        return f"floating tag '{tag}' (name the exact version the digest is)"
    return None


def templated(ref):
    return "$" in ref or "{{" in ref


def scan_dockerfile(rel, lines, out):
    stages = set()
    for n, line in enumerate(lines, 1):
        if line.lstrip().startswith("#"):
            continue
        m = FROM_LINE.match(line)
        if m:
            ref, stage = m.group(1), m.group(2)
            if ref.lower() != "scratch" and ref.lower() not in stages and not templated(ref):
                out.append((rel, n, ref))
            if stage:
                stages.add(stage.lower())
            continue
        m = COPY_FROM.match(line)
        if m:
            ref = m.group(1)
            if ref.lower() not in stages and not re.fullmatch(r"\d+", ref) and not templated(ref):
                out.append((rel, n, ref))


def scan_yaml(rel, lines, values, out):
    for n, line in enumerate(lines, 1):
        if line.lstrip().startswith("#"):
            continue
        m = IMAGE_LINE.match(line)
        if m and not templated(m.group(1)):
            out.append((rel, n, m.group(1)))
        if not values:
            continue
        m = REPO_KEY.match(line)
        if not m or templated(m.group(2)):
            continue
        indent, repo = len(m.group(1)), m.group(2)
        tag = digest = None
        for k in list(range(n - 2, -1, -1)) + list(range(n, len(lines))):   # siblings before, then after
            other = lines[k]
            if not other.strip() or other.lstrip().startswith("#"):
                continue
            ind = len(other) - len(other.lstrip())
            if ind < indent:
                if k < n - 1:
                    continue        # left the block going up; keep scanning downward
                break
            if ind != indent:
                continue
            t = re.match(r"\s*tag:\s*['\"]?([^'\"#\s]*)", other)
            d = re.match(r"\s*digest:\s*['\"]?(sha256:[0-9a-f]{64})", other)
            if t:
                tag = t.group(1)
            if d:
                digest = d.group(1)
        ref = repo + (f":{tag}" if tag else "") + (f"@{digest}" if digest and "@" not in (tag or "") else "")
        out.append((rel, n, ref))


found = []
for dirpath, dirnames, filenames in os.walk(root):
    dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
    for fn in filenames:
        path = os.path.join(dirpath, fn)
        rel = os.path.relpath(path, root).replace(os.sep, "/")
        if rel.startswith(SKIP_PREFIXES) or rel == "image-pin-exemptions.yaml":
            continue
        is_docker = fn.startswith("Dockerfile") or fn.endswith(".Dockerfile")
        is_yaml = fn.endswith((".yaml", ".yml"))
        if not (is_docker or is_yaml):
            continue
        try:
            with open(path, encoding="utf-8", errors="replace") as f:
                lines = f.read().splitlines()
        except OSError:
            continue
        if is_docker:
            scan_dockerfile(rel, lines, found)
        else:
            scan_yaml(rel, lines, "values" in fn, found)

if not found:
    print(f"check-image-pins: no image found under {root} — nothing checked")
    sys.exit(2)

exempt, bad_ex = {}, []
ex_path = os.path.join(root, "image-pin-exemptions.yaml")
if os.path.exists(ex_path):
    doc = yaml.safe_load(open(ex_path)) or {}
    for i, e in enumerate(doc.get("exemptions") or []):
        key = (str(e.get("file", "")), str(e.get("image", "")))
        if not str(e.get("reason", "")).strip():
            bad_ex.append(f"image-pin-exemptions.yaml entry {i + 1} ({key[0]} {key[1]}): no reason")
        exempt[key] = False

bad, n_exempt = [], 0
for rel, n, ref in found:
    why = problem(ref)
    if not why:
        continue
    if (rel, ref) in exempt:
        exempt[(rel, ref)] = True
        n_exempt += 1
        continue
    bad.append(f"{rel}:{n}: {ref} — {why}")
bad += [f"image-pin-exemptions.yaml: stale exemption {f} {img} — no such image there any more; remove the entry"
        for (f, img), used in exempt.items() if not used]
bad += bad_ex

files = len({r for r, _, _ in found})
if bad:
    print(f"check-image-pins: FAIL — {len(bad)} problem(s) across {len(found)} image(s) in {files} file(s):")
    print("\n".join("  " + b for b in bad))
    print("Fix: docs/runbooks/woodpecker.md § Image pins.")
    sys.exit(1)
print(f"check-image-pins: OK — {len(found)} image(s) in {files} file(s): each pinned, own-registry versioned, "
      f"or one of {n_exempt} exempt with a reason")
PY
