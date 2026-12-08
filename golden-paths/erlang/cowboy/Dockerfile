# Golden path Erlang / Cowboy. Multi-stage: rebar3 release (self-contained, bundles ERTS) → slim runtime.
# buildkit → registry.weyland.lab/golden-erlang-cowboy.
FROM erlang:27.3.4.19@sha256:86bb5bb89e544fe9da3ee463da275afb639379d15633308e3ec6a8574bb12d5a AS build
WORKDIR /app
COPY rebar.config rebar.lock ./
RUN rebar3 deps
COPY . .
# relx `mode, prod` (rebar.config) bundles ERTS into the release regardless of rebar3 profile.
RUN rebar3 release
# B267: the integration tier's clients (the `integration` profile) never reach the release; fail the build if one does.
RUN for d in epgsql eredis brod kafka_protocol erlcloud lhttpc; do \
      if ls _build/default/rel/golden_cowboy/lib | grep -q "^$d-"; then echo "integration client $d is in the release" >&2; exit 1; fi; \
    done

# The release bundles ERTS, so the runtime needs only the shared libs OTP links against (openssl,
# ncurses, libstdc++ via debian-slim). bookworm-slim matches the erlang:27 (bookworm) build base;
# an alpine/musl runtime would break the glibc-linked bundled ERTS.
FROM debian:bookworm-20261123-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e
WORKDIR /app
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser \
 && apt-get update && apt-get install -y --no-install-recommends libncurses6 openssl ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY --from=build /app/_build/default/rel/golden_cowboy ./
COPY smoke ./smoke
USER 10001
EXPOSE 8080
CMD ["bin/golden_cowboy", "foreground"]
