# Golden path Frontend/Vite+React. Multi-stage: vite build → alpine runtime serving dist/ via server.mjs (which also
# proxies /api to GOLDEN_API_URL). The smoke (B269) serves the recorded contract fixture and renders /items and
# /items/1 from the built bundle in jsdom, a runtime dependency for that reason.
# buildkit → registry.weyland.lab/golden-frontend-vite-react.
FROM node:24.22.3-alpine3.24@sha256:116b800c3754b440ee0aa3ed2f20f5bf3d99a554bfd9adeea09ea8017f6e85f5 AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund --loglevel=error
COPY . .
RUN npm run build

FROM node:24.22.3-alpine3.24@sha256:116b800c3754b440ee0aa3ed2f20f5bf3d99a554bfd9adeea09ea8017f6e85f5
WORKDIR /app
RUN adduser -D -u 10001 appuser && apk add --no-cache curl
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund --loglevel=error
COPY --from=build /app/dist ./dist
COPY server.mjs ./
COPY server ./server
COPY smoke ./smoke
COPY contract/items.json ./contract/items.json
USER 10001
EXPOSE 8080
CMD ["node", "server.mjs"]
