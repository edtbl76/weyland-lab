# Golden path Julia / Oxygen.jl (deep contract v2, B268). Multi-stage: julia build (instantiate + precompile the pinned
# Manifest) -> julia runtime (non-root, curl for the smoke). Pinned to 1.11.9 (it floated on `1.11`). buildkit ->
# registry.weyland.lab/golden-julia-oxygen. LibPQ (the integration tier's client) is a weak dependency: instantiate
# never installs it, the build fails if it did, and a configured GOLDEN_DATABASE_URL stops startup instead.
FROM julia:1.11.9@sha256:d5ee107d21db337c1d5b32c1c1abb4d5711fc13d8339bee35d48d1512efe0917 AS build
ENV JULIA_DEPOT_PATH=/depot
WORKDIR /app
# Pinned deps first so the precompile layer caches across source-only edits.
COPY Project.toml Manifest.toml ./
COPY src ./src
COPY ext ./ext
RUN julia --project=. -e 'using Pkg; Pkg.instantiate(); Pkg.precompile()' \
    && if ls /depot/packages | grep -qx LibPQ; then echo "LibPQ is in the image" >&2; exit 1; fi

FROM julia:1.11.9@sha256:d5ee107d21db337c1d5b32c1c1abb4d5711fc13d8339bee35d48d1512efe0917
ENV JULIA_DEPOT_PATH=/depot
WORKDIR /app
# Non-root runtime user + curl for the ephemeral smoke.
RUN useradd -m -u 10001 appuser \
    && apt-get update \
    && apt-get install -y --no-install-recommends curl \
    && rm -rf /var/lib/apt/lists/*
# Precompiled depot from the build stage (same /depot + /app paths -> cache stays valid, no recompile).
COPY --from=build --chown=10001:10001 /depot /depot
COPY --chown=10001:10001 Project.toml Manifest.toml main.jl ./
COPY --chown=10001:10001 src ./src
COPY --chown=10001:10001 ext ./ext
COPY --chown=10001:10001 smoke ./smoke
USER 10001
EXPOSE 8080
# Julia's runtime ends the process on SIGTERM itself (no hook, no drain); main.jl drains on SIGUSR2 instead
# (src/server.jl), so Kubernetes sends that.
STOPSIGNAL SIGUSR2
CMD ["julia", "--project=.", "main.jl"]
