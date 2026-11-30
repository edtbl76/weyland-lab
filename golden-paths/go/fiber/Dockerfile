# Golden path Go / fiber. Multi-stage: golang build → alpine run. buildkit → registry.weyland.lab/golden-go-fiber.
# The default build has no backend clients (they compile only with -tags backends); the guard below fails the
# build if one is ever linked in. v2smoke is the deep contract v2 smoke (.smoke), stdlib only.
FROM golang:1.26-alpine AS build
WORKDIR /app
COPY go.mod go.sum* ./
COPY shared/go.mod shared/
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -o server . \
 && (cd shared && CGO_ENABLED=0 go build -o /app/v2smoke ./v2smoke) \
 && go version -m server > deps.txt \
 && grep -q 'github.com/gofiber/fiber/v2' deps.txt \
 && if grep -E 'jackc/pgx|redis/go-redis|twmb/franz-go|minio/minio-go' deps.txt; then echo 'a backend client is in the default binary' >&2; exit 1; fi
FROM alpine:3.20
WORKDIR /app
RUN adduser -D -u 10001 appuser
COPY --from=build /app/server /app/v2smoke ./
USER 10001
EXPOSE 8080
CMD ["./server"]
