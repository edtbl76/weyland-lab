# Golden path Rust / Rocket. Multi-stage: rust build → debian-slim run. buildkit → registry.weyland.lab/golden-rust-rocket.
# The default build has no backend clients (they compile only with --features backends); the guard below fails the
# build if one is ever in the default dependency tree. v2smoke is the deep contract v2 smoke (.smoke), std + serde_json.
FROM rust:1-slim AS build
WORKDIR /app
COPY Cargo.toml Cargo.lock ./
COPY shared ./shared
COPY src ./src
RUN cargo build --release --locked --bins \
 && cargo tree --locked -e normal --prefix none -p golden-rust-rocket > deps.txt \
 && grep -q '^rocket v' deps.txt \
 && if grep -E '^(sqlx|redis|rdkafka|aws-sdk-s3) v' deps.txt; then echo 'a backend client is in the default build' >&2; exit 1; fi
FROM debian:bookworm-slim
WORKDIR /app
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser \
    && apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/*
COPY --from=build /app/target/release/server /app/target/release/v2smoke ./
USER 10001
EXPOSE 8080
CMD ["./server"]
