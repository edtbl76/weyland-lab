# Golden path Go / net/http. Multi-stage: golang build → alpine run. buildkit → registry.weyland.lab/golden-go-nethttp.
# The default build has no backend clients (they compile only with -tags backends); the guard below fails the
# build if one is ever linked in. v2smoke is the deep contract v2 smoke (.smoke), stdlib only.
FROM golang:1.26.11-alpine3.24@sha256:ecb67f987aa1a57794c91d19ade7ae0209f2f0f5496aaef9e6ae85ddf92d02ab AS build
WORKDIR /app
COPY go.mod go.sum* ./
COPY shared/go.mod shared/
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -o server . \
 && (cd shared && CGO_ENABLED=0 go build -o /app/v2smoke ./v2smoke) \
 && go version -m server > deps.txt \
 && grep -q 'prometheus/client_golang' deps.txt \
 && if grep -E 'jackc/pgx|redis/go-redis|twmb/franz-go|minio/minio-go|go-playground/validator' deps.txt; then echo 'a backend client or a validation library is in the stdlib-only binary' >&2; exit 1; fi
FROM alpine:3.20.10@sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc
WORKDIR /app
RUN adduser -D -u 10001 appuser
COPY --from=build /app/server /app/v2smoke ./
USER 10001
EXPOSE 8080
CMD ["./server"]
