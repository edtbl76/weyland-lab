# Golden path Frontend/Vite+React. Multi-stage: vite build → alpine runtime serving dist/ via server.mjs (which also
# proxies /api to GOLDEN_API_URL). The smoke (B269) serves the recorded contract fixture and renders /items and
# /items/1 from the built bundle in jsdom, a runtime dependency for that reason.
# buildkit → registry.weyland.lab/golden-frontend-vite-react.
FROM node:24-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund --loglevel=error
COPY . .
RUN npm run build

FROM node:24-alpine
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
