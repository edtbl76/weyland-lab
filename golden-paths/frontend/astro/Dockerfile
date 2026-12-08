# Golden path Frontend/Astro. Multi-stage: astro build (SSR) → alpine runtime. buildkit → registry.weyland.lab/golden-frontend-astro.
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
COPY smoke ./smoke
COPY contract/items.json ./contract/items.json
USER 10001
EXPOSE 8080
ENV HOST=0.0.0.0 PORT=8080
CMD ["node", "./dist/server/entry.mjs"]
