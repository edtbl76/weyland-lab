# Golden path Frontend/React Router (Remix until 2026-10-27). Multi-stage: react-router build → alpine runtime (react-router-serve).
# buildkit → registry.weyland.lab/golden-frontend-react-router.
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
COPY --from=build /app/build ./build
COPY smoke ./smoke
COPY contract/items.json ./contract/items.json
USER 10001
EXPOSE 8080
ENV PORT=8080
CMD ["npm", "run", "start"]
