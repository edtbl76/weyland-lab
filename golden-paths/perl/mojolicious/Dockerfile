# Golden path Perl / Mojolicious (B164; deep contract v2, B268). Multi-stage: perl:5.40 build (cpanm --installdeps into
# a self-contained local::lib, every distribution pinned in the cpanfile) -> perl:5.40-slim run.
# buildkit -> registry.weyland.lab/golden-perl-mojolicious.
FROM perl:5.40.5@sha256:8b79eccd677096b51fd6181d0bed59d806a3402c6b82813b97901d5e7cc35267 AS build
WORKDIR /app
COPY cpanfile cpanfile.index ./
# The runtime set only: the cpanfile's `integration` feature (Mojo::Pg, DBD::Pg) is never installed here.
# --mirror-index: every module resolves to its cpanfile pin, never CPAN's newest (scripts/perl-lock-index.py, 2026-12-22).
RUN cpanm --local-lib=/app/local --mirror-index cpanfile.index --mirror https://cpan.metacpan.org --installdeps --notest .
# The integration tier's client never reaches the image; fail the build if it did.
RUN if find /app/local -path '*DBD/Pg*' -o -path '*Mojo/Pg.pm' | grep -q .; then \
      echo "integration client (DBD::Pg / Mojo::Pg) is in the image" >&2; exit 1; fi
COPY lib ./lib
COPY script ./script
COPY smoke ./smoke

# Minimal non-root runtime: the interpreter + the vendored deps + curl/sh for the .smoke harness.
FROM perl:5.40.5-slim@sha256:6de6c5ca04dd4a5abcc444eca75a7ad2ecfdf751b0fbb0e15282db85f41cfddc
WORKDIR /app
RUN apt-get update \
  && apt-get install -y --no-install-recommends curl ca-certificates \
  && rm -rf /var/lib/apt/lists/* \
  && useradd -u 10001 -m appuser
COPY --from=build /app /app
ENV PERL5LIB=/app/local/lib/perl5 PORT=8080
ENV PATH=/app/local/bin:$PATH
USER 10001
EXPOSE 8080
CMD ["perl", "script/golden_perl_mojolicious"]
