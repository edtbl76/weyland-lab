# Golden path Haskell / Scotty (deep contract v2, B268). Multi-stage: haskell:9.8.4 build (cabal) -> debian
# bookworm-slim run. Pinned to 9.8.4 (it floated on 9.8). buildkit -> registry.weyland.lab/golden-haskell-scotty. The
# integration tier (integration/: the Postgres store) is a package of its own and is never built here: a configured
# GOLDEN_DATABASE_URL stops startup instead.
#
# NOTE: GHC builds are SLOW — the Scotty dependency graph (warp/wai/aeson/...) compiles from
# source on the first build (10-30 min cold). Dependencies are built in their own cached layer
# (COPY the .cabal/project first, then `cabal build --only-dependencies`) so source edits reuse it.
# bullseye-slim MATCHES haskell:9.8's own base (Debian 11), so the dynamically-linked binary's
# glibc + libffi7 line up; a newer slim (bookworm libffi8) would break it at runtime.
FROM haskell:9.8.4@sha256:ed21f5c111bcdaff2350b5d9efe66345868e8e0dfd9bd5e570ba43a2f6b755ff AS build
WORKDIR /app
# One COPY: the executable depends on the in-package library, so --only-dependencies can't
# pre-build deps without the sources anyway. cabal.project.freeze pins every version; the whole
# Scotty graph compiles in a couple of minutes. Copy the produced binary to a stable path.
# (.dockerignore keeps dist-newstyle out of the context.)
COPY . .
RUN if grep -q 'postgresql-simple' cabal.project.freeze; then echo "postgresql-simple is in the service's freeze" >&2; exit 1; fi \
  && cabal update \
  && cabal build exe:golden-haskell-scotty \
  && cp "$(cabal list-bin exe:golden-haskell-scotty)" /app/server

# Minimal non-root runtime. NOTE: haskell:9.8's base (Debian 11 bullseye) is EOL — its apt repos
# 404 (packages moved to archive.debian.org). So the runtime is the SUPPORTED bookworm-slim:
# glibc is backward-compatible, so the bullseye-built binary runs on bookworm's newer glibc, and
# curl/ca-certificates install from a live repo. The one library that differs is libffi: the GHC
# RTS links libffi.so.7 (bullseye) but bookworm ships libffi8 — so carry libffi.so.7 over from the
# build stage. libgmp.so.10 exists on both, installed from bookworm.
FROM debian:bookworm-20261123-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e
WORKDIR /app
RUN apt-get update \
  && apt-get install -y --no-install-recommends libgmp10 ca-certificates curl \
  && rm -rf /var/lib/apt/lists/* \
  && useradd -u 10001 -m appuser
COPY --from=build /usr/lib/x86_64-linux-gnu/libffi.so.7* /usr/lib/x86_64-linux-gnu/
COPY --from=build /app/server /app/server
COPY smoke /app/smoke
USER 10001
EXPOSE 8080
CMD ["/app/server"]
