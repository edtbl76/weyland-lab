# Golden path Rust / Rocket. Multi-stage: rust build → debian-slim run. buildkit → registry.weyland.lab/golden-rust-rocket.
# The default build has no backend clients (they compile only with --features backends); the guard below fails the
# build if one is ever in the default dependency tree. v2smoke is the deep contract v2 smoke (.smoke), std + serde_json.
FROM rust:1.100.0-slim@sha256:24516ae4487ab804e3db145c93f7240e58e225587ab9b7c62ea31a218727bf67 AS build
WORKDIR /app
COPY Cargo.toml Cargo.lock ./
COPY shared ./shared
COPY src ./src
RUN cargo build --release --locked --bins \
 && cargo tree --locked -e normal --prefix none -p golden-rust-rocket > deps.txt \
 && grep -q '^rocket v' deps.txt \
 && if grep -E '^(sqlx|redis|rdkafka|aws-sdk-s3) v' deps.txt; then echo 'a backend client is in the default build' >&2; exit 1; fi
FROM debian:bookworm-20261123-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e
WORKDIR /app
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser \
    && apt-get update && apt-get install -y --no-install-recommends ca-certificates && rm -rf /var/lib/apt/lists/*
COPY --from=build /app/target/release/server /app/target/release/v2smoke ./
USER 10001
EXPOSE 8080
CMD ["./server"]
