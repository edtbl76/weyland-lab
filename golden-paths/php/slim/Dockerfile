# Golden path PHP / Slim on FrankenPHP worker mode (B266). Multi-stage: Composer (no dev packages) -> the FrankenPHP
# runtime. buildkit -> registry.weyland.lab/golden-php-slim.
FROM dunglas/frankenphp:1.13.5-php8.4.27@sha256:8f0d509ad824fa86da88b55c5ea9f1605380f423ab55ec3a72864cc223491bfd AS build
COPY --from=composer:2.8.12@sha256:5248900ab8b5f7f880c2d62180e40960cd87f60149ec9a1abfd62ac72a02577c /usr/bin/composer /usr/bin/composer
RUN apt-get update && apt-get install -y --no-install-recommends unzip && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY composer.json composer.lock ./
RUN composer install --no-dev --no-interaction --no-progress --optimize-autoloader
# The integration tier's clients (require-dev: predis, aws-sdk-php) never reach the image; fail the build if one does.
RUN for p in predis aws phpunit; do \
      if [ -e "vendor/$p" ]; then echo "integration/dev package vendor/$p is in the image" >&2; exit 1; fi; \
    done

FROM dunglas/frankenphp:1.13.5-php8.4.27@sha256:8f0d509ad824fa86da88b55c5ea9f1605380f423ab55ec3a72864cc223491bfd
WORKDIR /app
# Rootless: Caddy keeps its config and data under XDG dirs this user owns; port 8080 needs no capability.
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin appuser \
 && mkdir -p /home/appuser/.config /home/appuser/.local/share && chown -R 10001 /home/appuser
ENV HOME=/home/appuser XDG_CONFIG_HOME=/home/appuser/.config XDG_DATA_HOME=/home/appuser/.local/share PORT=8080
COPY --from=build /app/vendor ./vendor
COPY src ./src
COPY public ./public
COPY smoke ./smoke
COPY Caddyfile composer.json ./
USER 10001
EXPOSE 8080
CMD ["frankenphp", "run", "--config", "/app/Caddyfile"]
