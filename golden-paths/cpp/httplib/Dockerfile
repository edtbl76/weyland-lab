# Golden path C++ / cpp-httplib, deep contract v2 (B268). Multi-stage: cmake build (fetches cpp-httplib at its pinned
# tag; nlohmann/json is Debian's, header-only) -> slim runtime. buildkit -> registry.weyland.lab/golden-cpp-httplib.
#
# Pinned (B268, the 14-day rule): gcc 14.3.0 (gcc:14 moved to 14.4 on 2026-11-25) and the dated trixie runtime. The
# server links libstdc++/libgcc statically (see CMakeLists), so the runtime needs only libc + pthread (both glibc) + curl
# for the smoke; both stages are trixie (glibc 2.41): an older runtime cannot start it (it pulls a GLIBC_2.38 symbol).
FROM gcc:14.3.0@sha256:4e2d22617a3b4af1ad0150ba6ca3cb8a975c44c1abac6f9a09870b93cb5c363b AS build
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends cmake git nlohmann-json3-dev \
 && rm -rf /var/lib/apt/lists/*
COPY CMakeLists.txt ./
COPY src src
COPY test test
# Only the server: the tests never reach the image.
RUN cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build --target golden-cpp-httplib

FROM debian:trixie-20261104-slim@sha256:a72b4433de1cf7d6bae0c4cee74d0547f58601a643b3375f070c51600d63b6b2
WORKDIR /app
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser \
 && apt-get update && apt-get install -y --no-install-recommends curl && rm -rf /var/lib/apt/lists/*
COPY --from=build /app/build/golden-cpp-httplib ./app
COPY smoke /app/smoke
USER 10001
EXPOSE 8080
CMD ["./app"]
