// GENERATED from golden-paths-shared/go/shared/contract/backends.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
//go:build backends

// The API-level integration test (B264): a path's own app on a REAL Postgres store. Behind the `backends` tag, so only
// the integration-go CI step (golden-integration.sh go) compiles it; a missing GOLDEN_DATABASE_URL fails the test.
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
package contract

import (
	"encoding/json"
	"fmt"
	"os"
	"testing"

	"weyland.lab/golden/shared"
)

// RunPostgres creates an item through the API, then reads it back through a NEW app on a NEW connection: the API
// is on the database, not on memory.
func RunPostgres(t *testing.T, newApp func(Options) App) {
	url := os.Getenv("GOLDEN_DATABASE_URL")
	if url == "" {
		t.Fatal("integration tier: GOLDEN_DATABASE_URL is not set; refusing to run (an unchecked backend is never 'passed')")
	}
	settings, _ := shared.SettingsFrom(shared.MapEnv(nil))
	open := func() *harness {
		h := &harness{t: t}
		h.app = newApp(Options{Settings: settings, Store: &shared.PostgresItemStore{URL: url}, Log: h.log})
		return h
	}

	first := open()
	made := first.call("POST", "/items", `{"name":"api-postgres","tags":["it"]}`, "")
	var item shared.Item
	if made.status != 201 || json.Unmarshal([]byte(made.body), &item) != nil || item.ID < 1 {
		t.Fatalf("create through the API: %d %s", made.status, made.body)
	}
	first.app.Close()

	second := open()
	defer second.app.Close()
	got := second.call("GET", fmt.Sprintf("/items/%d", item.ID), "", "")
	if got.status != 200 || got.body != made.body {
		t.Fatalf("after a new app on a new connection: %d %s, want %s", got.status, got.body, made.body)
	}
}
