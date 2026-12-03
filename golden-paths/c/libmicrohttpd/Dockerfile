# Golden path C / libmicrohttpd, deep contract v2 (B268). Multi-stage: cmake build -> slim runtime with the
# libmicrohttpd and cJSON runtime libraries. buildkit -> registry.weyland.lab/golden-c-libmicrohttpd.
#
# Pinned (B268, the 14-day rule): gcc 14.3.0 (gcc:14 moved to 14.4 on 2026-11-25) and the dated trixie runtime. Both
# are Debian trixie (glibc 2.41), so the runtime matches the build: a mismatched runtime is the glibc-skew trap.
FROM gcc:14.3.0 AS build
WORKDIR /app
RUN apt-get update && apt-get install -y --no-install-recommends cmake pkg-config libmicrohttpd-dev libcjson-dev \
 && rm -rf /var/lib/apt/lists/*
COPY CMakeLists.txt ./
COPY src src
COPY test test
# Only the server: the test program never reaches the image.
RUN cmake -S . -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build --target golden-c-libmicrohttpd

FROM debian:trixie-20261104-slim
WORKDIR /app
# curl for the .smoke harness (the long tail's shared POSIX-sh v2 smoke)
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser \
 && apt-get update && apt-get install -y --no-install-recommends libmicrohttpd12t64 libcjson1 curl \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /app/build/golden-c-libmicrohttpd ./app
COPY smoke /app/smoke
USER 10001
EXPOSE 8080
CMD ["./app"]
