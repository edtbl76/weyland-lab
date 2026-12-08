# Golden path Dart / shelf (deep contract v2, B268). Multi-stage: dart 3.14.0 build (dart compile exe) -> debian trixie
# slim run. Both pinned (they floated on dart:stable and trixie-slim): trixie matches the dart image's own base
# (Debian 13), so the AOT exe's glibc lines up. buildkit -> registry.weyland.lab/golden-dart-shelf. The integration
# tier (integration/: the Postgres store) is a package of its own and is never built here: a configured
# GOLDEN_DATABASE_URL stops startup instead.
FROM dart:3.14.0@sha256:c78970229c8944bd6076caf4e5977ef569ba66750d301a2149f63b41a6725cec AS build
WORKDIR /app
COPY pubspec.yaml pubspec.lock ./
RUN dart pub get --enforce-lockfile
COPY lib ./lib
COPY bin ./bin
RUN dart pub get --offline --enforce-lockfile \
  && if grep -q '^  postgres:' pubspec.lock; then echo "postgres is in the service's lock" >&2; exit 1; fi \
  && dart compile exe bin/server.dart -o /app/server

# Minimal non-root runtime: the self-contained AOT exe + curl/sh for the smoke.
FROM debian:trixie-20261104-slim@sha256:a72b4433de1cf7d6bae0c4cee74d0547f58601a643b3375f070c51600d63b6b2
WORKDIR /app
RUN apt-get update \
  && apt-get install -y --no-install-recommends curl ca-certificates \
  && rm -rf /var/lib/apt/lists/* \
  && useradd -u 10001 -m appuser
COPY --from=build /app/server /app/server
COPY smoke /app/smoke
USER 10001
EXPOSE 8080
CMD ["/app/server"]
