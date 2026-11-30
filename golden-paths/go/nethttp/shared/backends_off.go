// GENERATED from golden-paths-shared/go/shared/backends_off.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
//go:build !backends

// The default build: the in-memory store only, so the binary (the image) carries no backend client. A configured
// backend is a startup failure here, never a silent fallback to memory: build with `-tags backends` (backends.go).
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
package shared

import "errors"

// ErrBuiltWithoutBackends is the refusal when GOLDEN_DATABASE_URL is set in a default build.
var ErrBuiltWithoutBackends = errors.New("GOLDEN_DATABASE_URL is set but this binary was built without backends: build with -tags backends")

// StoreFromEnv is the in-memory store, or the refusal above when a backend is configured.
func StoreFromEnv(lookup func(string) (string, bool)) (ItemStore, error) {
	if url, ok := lookup("GOLDEN_DATABASE_URL"); ok && url != "" {
		return nil, ErrBuiltWithoutBackends
	}
	return NewInMemoryItemStore(), nil
}
