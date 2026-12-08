# Genre-classifier trainer image. Built + pushed to the MinIO-backed registry (registry.weyland.lab), then
# pulled + run ephemerally on rogueone (docker run --rm). Self-contained: given only a mounted kubeconfig it
# fetches its own creds (ensure_creds) and reaches the cluster at the LAN NodePorts of mlflow/minio/lakefs
# (entrypoint.sh; NodePorts only since B218, the lab never port-forwards) — so the run needs no --network host and no
# secrets on the command line.
FROM python:3.11.18-slim@sha256:7032841967d07aa3353905945dc186901c89b6b319c61425f4439f677a4a8a34

# kubectl → reading the creds Secrets (entrypoint.sh); bash → its /dev/tcp NodePort readiness checks.
RUN apt-get update && apt-get install -y --no-install-recommends curl bash ca-certificates \
    && curl -fsSL https://dl.k8s.io/release/v1.30.5/bin/linux/amd64/kubectl -o /usr/local/bin/kubectl \
    && chmod +x /usr/local/bin/kubectl \
    && apt-get purge -y curl && apt-get autoremove -y && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY requirements.txt .
# 2026-10-16: no unpinned `pip install --upgrade pip` first: every package is pinned in requirements.txt, so the
# base image's pip resolves it the same (scripts/check-dockerfile-installs.sh).
RUN pip install --no-cache-dir -r requirements.txt
COPY train_genre.py entrypoint.sh ./
RUN chmod +x entrypoint.sh

# B47: run as non-root. HOME=/app (owned by appuser) so kubectl config + HF model cache are writable at runtime;
# the ephemeral run mounts a kubeconfig read-only and its in-container port-forwards use unprivileged ports.
RUN useradd -u 10001 -m appuser && chown -R appuser /app
ENV HOME=/app
USER appuser

# Args after the image name flow through entrypoint.sh to the script, e.g. `… genre-trainer --source silver`.
ENTRYPOINT ["./entrypoint.sh"]
