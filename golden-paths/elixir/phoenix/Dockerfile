# Golden path Elixir / Phoenix (API-only). Multi-stage: mix release (bundles ERTS) → slim runtime.
# buildkit → registry.weyland.lab/golden-elixir-phoenix.
FROM elixir:1.17.3@sha256:ef91fd78deadec83d011aad34a83f16fd14e84763e8f346a3c9e3bd8acbff560 AS build
WORKDIR /app
ENV MIX_ENV=prod
RUN mix local.hex --force && mix local.rebar --force
COPY mix.exs mix.lock ./
RUN mix deps.get --only prod
COPY config config
COPY lib lib
RUN mix deps.compile && mix compile && mix release
# B267: the integration tier's clients (`only: :integration`) never reach the release; fail the build if one does.
RUN for d in postgrex redix brod kafka_protocol ex_aws ex_aws_s3 hackney; do \
      if ls _build/prod/rel/golden_phoenix/lib | grep -q "^$d-"; then echo "integration client $d is in the release" >&2; exit 1; fi; \
    done

# The release bundles ERTS, so the runtime needs only the shared libs OTP links against.
# bookworm-slim matches the elixir:1.17 (bookworm) build base.
FROM debian:bookworm-20261123-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e
WORKDIR /app
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser \
 && apt-get update && apt-get install -y --no-install-recommends libncurses6 openssl ca-certificates \
 && rm -rf /var/lib/apt/lists/*
# LAN-only $0 canary: PHX_SERVER makes the release serve; a fixed non-secret SECRET_KEY_BASE (>=64 bytes)
# so boot never demands a real one. A real service injects both at runtime and never bakes a secret.
ENV PHX_SERVER=true PORT=8080 \
    SECRET_KEY_BASE=golden-elixir-phoenix-lab-canary-not-a-secret-0000000000000000000
COPY --from=build /app/_build/prod/rel/golden_phoenix ./
USER 10001
EXPOSE 8080
CMD ["bin/golden_phoenix", "start"]
