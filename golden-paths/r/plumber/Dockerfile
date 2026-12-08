# Golden path R / plumber (deep contract v2, B268). Multi-stage: install the runtime packages -> a rootless runtime on
# the same base. Pinned: R 4.6.2 (rocker/r-ver:4.6.2; it floated on `4`), and every package from ONE dated Posit
# Package Manager snapshot (2026-11-15), so the whole dependency tree is fixed and each version is at least 14 days old
# (rocker's own repo setting is `latest`). buildkit -> registry.weyland.lab/golden-r-plumber. The integration tier's
# client (RPostgres + DBI) is never installed here: a configured GOLDEN_DATABASE_URL stops startup instead.
FROM rocker/r-ver:4.6.2@sha256:b344cf44c8cfb787d9e091cb88a9694fbc771e7600edaa7b545030babfc05bf3 AS build
RUN echo 'options(repos = c(CRAN = "https://p3m.dev/cran/__linux__/resolute/2026-11-15"))' >> /usr/local/lib/R/etc/Rprofile.site \
  && Rscript -e 'install.packages(c("plumber", "jsonlite", "otel", "otelsdk"))' \
  && Rscript -e 'stopifnot(all(c("plumber", "jsonlite", "otel", "otelsdk") %in% rownames(installed.packages())))' \
  && Rscript -e 'stopifnot(!any(c("RPostgres", "DBI") %in% rownames(installed.packages())))'

FROM rocker/r-ver:4.6.2@sha256:b344cf44c8cfb787d9e091cb88a9694fbc771e7600edaa7b545030babfc05bf3
WORKDIR /app
# curl: the smoke; libprotobuf32t64: otelsdk's OTLP exporter links it (C11)
RUN apt-get update \
  && apt-get install -y --no-install-recommends curl ca-certificates libprotobuf32t64 \
  && rm -rf /var/lib/apt/lists/* \
  && useradd -u 10001 -m appuser
COPY --from=build /usr/local/lib/R/site-library /usr/local/lib/R/site-library
COPY plumber.R entrypoint.R run.sh ./
COPY R ./R
COPY smoke ./smoke
USER 10001
EXPOSE 8080
# run.sh turns SIGTERM into the stop file R's service loop checks, so a stop drains (R/server.R).
CMD ["sh", "run.sh"]
