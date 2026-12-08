# Golden path — Python / FastAPI. Multi-stage, non-root, minimal. buildkit builds to
# registry.weyland.lab/golden-python-fastapi. The ephemeral Job runs this image, hits /ready + /hello,
# and exits. A scaffolded real service inherits this Dockerfile.
FROM python:3.12.16-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016 AS deps
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

FROM python:3.12.16-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016
WORKDIR /app
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser
COPY --from=deps /install /usr/local
# items_store.py / items_backends.py: the shared store, synced from golden-paths-shared/python (B261).
COPY main.py smoke.py v2_smoke.py items_store.py items_backends.py .
USER 10001
EXPOSE 8080
# readinessProbe target: GET /ready (the SMOKE gate + the ephemeral Job assert this).
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8080"]
