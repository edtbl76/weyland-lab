//go:build backends

// Deep contract v2, integration tier (B264): this path's own API on a REAL Postgres (and, through the shared module,
// Valkey, Redpanda and MinIO). Only the integration-go CI step compiles it (scripts/ci/golden-integration.sh go).
package main

import (
	"testing"

	"weyland.lab/golden/shared/contract"
)

func TestIntegrationApiPostgres(t *testing.T) { contract.RunPostgres(t, testApp) }
