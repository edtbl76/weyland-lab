# ── builder: export bge-base(768) + bge-small(384) → ONNX (U13). torch lives ONLY here and is thrown away. ──
# The RAG-KB embedder (SentenceTransformerResource) is bge-base; the datasets_lib vector-store hydrator is
# bge-small. We export both once (transformer graph → model.onnx + tokenizer.json); the runtime stage runs them
# on raw ONNX Runtime — no torch/transformers/sentence-transformers (and no CUDA wheel stack) at runtime.
FROM python:3.11.18-slim@sha256:7032841967d07aa3353905945dc186901c89b6b319c61425f4439f677a4a8a34 AS bge-export
# 2026-10-16: pinned (requirements-bge-export.txt, today's resolution; torch from the PyTorch CPU index).
COPY requirements-bge-export.txt /tmp/requirements-bge-export.txt
RUN pip install --no-cache-dir -r /tmp/requirements-bge-export.txt
# B216: export at the PINNED Hugging Face commits in onnx_models.json, then prove the export reproduces the deployed
# model's recorded output (a mismatch fails this build, naming the model). onnx_export.py is byte-identical to
# scripts/onnx_export.py (scripts/tests/onnx-export.bats). Runbook: docs/runbooks/onnx-models.md.
COPY onnx_export.py onnx_models.json /tmp/onnx/
ARG ONNX_EXPORT_RECORD=
RUN python /tmp/onnx/onnx_export.py build /tmp/onnx/onnx_models.json

# ── runtime ──────────────────────────────────────────────────────────────────────────────────────
FROM python:3.11.18-slim@sha256:7032841967d07aa3353905945dc186901c89b6b319c61425f4439f677a4a8a34

WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
    git \
    && rm -rf /var/lib/apt/lists/*

# Upgrade pip first — the base image's pip 24.0 crashes (TypeError: 'NoneType' object is not iterable, in its
# version parser) while resolving the pinned deps once a malformed version string lands on PyPI (hit 2026-08 around
# pyiceberg). Newer pip parses it fine. Incidental to B82 — just unblocks the build.
COPY requirements-pip.txt .
RUN pip install --no-cache-dir -r requirements-pip.txt
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# U13: the baked ONNX exports (from the builder stage) replace the old sentence-transformers model bake.
# onnx_embedder.py loads them from /app/bge_onnx_base (768) + /app/bge_onnx_small (384) — its ONNX_MODEL_DIRS
# defaults point here; ENV makes them explicit for the K8sRunLauncher run-pods spawned from this image.
COPY --from=bge-export /export/bge_onnx_base /app/bge_onnx_base
COPY --from=bge-export /export/bge_onnx_small /app/bge_onnx_small
ENV BGE_BASE_ONNX_DIR=/app/bge_onnx_base \
    BGE_SMALL_ONNX_DIR=/app/bge_onnx_small

COPY weyland_pipeline/ ./weyland_pipeline/
COPY feast_repo/ ./feast_repo/

# dbt project — parse at build → dbt/target/manifest.json (required by @dbt_assets at import time). `deps` pulls
# dbt_utils/dbt_expectations from the dbt hub; `parse` builds the manifest but does NOT connect (no Trino needed
# at build). DBT_PROFILES_DIR points at the in-project profiles.yml (env-var defaults render offline).
COPY dbt/ ./dbt/
RUN cd /app/dbt && DBT_PROFILES_DIR=/app/dbt dbt deps && DBT_PROFILES_DIR=/app/dbt dbt parse

# Soda Core (B1.6 L5 Slice C — data quality) in an ISOLATED venv: soda-core pins opentelemetry/click/ruamel at
# versions that clash with dagster+dbt+datahub in the main env, so it lives in its own /opt/soda-venv and is
# invoked as a subprocess by soda_scan_op. soda-core-trino pulls soda-core + the Trino connector. The venv is a
# heavy layer, so it precedes COPY soda/ — editing checks won't rebuild it.
# pip>=25 first: the base image's ensurepip pip (24.x) SEGFAULTS mid-resolve on this dep set when the layer cache
# misses (seen 2026-08-06) — the same class of pip bug the main-env install already works around.
COPY requirements-soda.txt .
RUN python -m venv /opt/soda-venv && /opt/soda-venv/bin/pip install --no-cache-dir -r requirements-soda.txt
COPY soda/ ./soda/

# Great Expectations (B77 part b — DQ profiling/validation showcase) in its OWN isolated venv: GE 0.18 pins
# sqlalchemy<2 + marshmallow that clash with the dagster+dbt+datahub main env, and acryl-datahub 1.7 dropped the
# native GE action — so GE runs alone (GE 0.18 + trino dialect + SA 1.4), shelled out from ge_validate_op, and the
# MAIN env's emit_ge_assertions() surfaces results to DataHub. pip PINNED to 25.x: base pip 24.0 AND pip 26.x both
# SIGSEGV (exit 139) resolving GE 0.18's graph; 25.x is the known-good window. `pandas<3` because GE 0.18 predates
# pandas 3 (unbounded `pandas>=1.3` otherwise pulls 3.0 → runtime + resolver trouble); numpy<2 is already GE-enforced.
COPY requirements-ge.txt .
RUN python -m venv /opt/ge-venv && /opt/ge-venv/bin/pip install --no-cache-dir -r requirements-ge.txt
COPY ge/ ./ge/

# datacontract-cli (B274 — the nightly ODCS contract test) in its OWN isolated venv: its Trino extra pins ibis, pandas 3
# and pyarrow, which are not dagster's. odcs_contract_test_op shells out to it, once per contract in /app/contracts.
# requirements-datacontract.txt is the full frozen venv (every pin at least 14 days old when taken); ~0.5 GB, so it sits
# before the contracts COPY: editing a contract won't rebuild it.
COPY requirements-datacontract.txt .
RUN python -m venv /opt/datacontract-venv && /opt/datacontract-venv/bin/pip install --no-cache-dir -r requirements-datacontract.txt
COPY contracts/ ./contracts/

# Ops scripts (feast_setup.py etc.) — run via `kubectl exec … python /app/scripts/<name>`. Last COPY so it never
# invalidates the cached dbt/deps layer above.
COPY scripts/ ./scripts/

EXPOSE 4000

# ROOT REQUIRED (B47 accepted exception): the embedding model is baked to /root/.cache at build, dbt writes
# /app/dbt/target at runtime, and the K8sRunLauncher spawns every pipeline run-pod FROM this image. Non-root means
# re-validating the whole platform for ~zero LAN-lab gain; the pod securityContext is the real mitigation instead.
# nosemgrep: dockerfile.security.missing-user.missing-user
CMD ["dagster", "api", "grpc", "-h", "0.0.0.0", "-p", "4000", "-m", "weyland_pipeline.definitions"]
