# Golden path Lua / OpenResty (deep contract v2, B268). Single stage on the official OpenResty alpine image (nginx +
# LuaJIT + cjson), pinned (1.31.9.1 is under 14 days old; this tag is 2026-10-31). buildkit ->
# registry.weyland.lab/golden-lua-openresty. Runs non-root: the whole process is `appuser`, port 8080 binds
# unprivileged, every writable path (pid, temp) is /tmp, logs go to stdout/stderr. The integration tier's client
# (pgmoon) is never installed here: a configured GOLDEN_DATABASE_URL stops nginx at startup instead.
FROM openresty/openresty:1.27.1.2-13-alpine@sha256:950d6b5cf5aef91da31745d5693e53dd292c33d6784ff7f52a08261712ce4b07

RUN apk add --no-cache curl \
    && adduser -D -u 10001 appuser

WORKDIR /app
COPY nginx.conf /app/nginx.conf
COPY lua/ /app/lua/
COPY smoke/ /app/smoke/
# The integration tier's client never reaches the image; fail the build if it did.
RUN if [ -e /usr/local/openresty/luajit/share/lua/5.1/pgmoon ]; then echo "pgmoon is in the image" >&2; exit 1; fi \
    && mkdir -p /app/logs && chown -R 10001:10001 /app

USER 10001
EXPOSE 8080
# nginx's graceful stop is SIGQUIT (in-flight requests finish, then exit_worker_by_lua closes the store); SIGTERM is
# its fast stop. Kubernetes sends the image's STOPSIGNAL.
STOPSIGNAL SIGQUIT
CMD ["openresty", "-p", "/app", "-c", "/app/nginx.conf", "-g", "daemon off;"]
