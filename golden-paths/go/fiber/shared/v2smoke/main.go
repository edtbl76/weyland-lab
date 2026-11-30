// GENERATED from golden-paths-shared/go/shared/v2smoke/main.go by scripts/sync-golden-shared.sh: edit the source, not this copy.
// Command v2smoke is the deep contract v2 smoke sequence, framework-neutral (B264; the Go twin of v2_smoke.py): it
// starts the server given as its arguments, waits for /ready, then runs /hello, create -> get -> list -> 404 envelope
// -> 422 envelope -> X-Request-ID echo. Stdlib only. Exit 0 every step held, 1 with the first failing step, 2 usage.
//
// SOURCE: golden-paths-shared/go/. Each path holds a synced copy (scripts/sync-golden-shared.sh).
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"strings"
	"time"
)

var base = "http://127.0.0.1:" + port()

func port() string {
	if p := os.Getenv("PORT"); p != "" {
		return p
	}
	return "8080"
}

type answer struct {
	status int
	body   map[string]any
	raw    string
	rid    string
}

func call(method, path, body, rid string) (answer, error) {
	var r io.Reader
	if body != "" {
		r = strings.NewReader(body)
	}
	req, _ := http.NewRequest(method, base+path, r)
	req.Header.Set("Content-Type", "application/json")
	if rid != "" {
		req.Header.Set("X-Request-ID", rid)
	}
	res, err := (&http.Client{Timeout: 5 * time.Second}).Do(req)
	if err != nil {
		return answer{}, err
	}
	defer res.Body.Close()
	raw, _ := io.ReadAll(res.Body)
	a := answer{status: res.StatusCode, raw: strings.TrimSpace(string(raw)), rid: res.Header.Get("X-Request-ID")}
	_ = json.NewDecoder(bytes.NewReader(raw)).Decode(&a.body)
	return a, nil
}

func errCode(a answer) string {
	if e, ok := a.body["error"].(map[string]any); ok {
		s, _ := e["code"].(string)
		return s
	}
	return ""
}

func sequence() string {
	hello, err := call("GET", "/hello", "", "")
	if err != nil || hello.status != 200 || hello.body["message"] != "hello, weyland" {
		return fmt.Sprintf("/hello returned %d %s %v", hello.status, hello.raw, err)
	}
	made, _ := call("POST", "/items", `{"name":"smoke","tags":["v2"]}`, "")
	id, _ := made.body["id"].(float64)
	if made.status != 201 || made.body["name"] != "smoke" || id < 1 {
		return fmt.Sprintf("create returned %d %s", made.status, made.raw)
	}
	got, _ := call("GET", fmt.Sprintf("/items/%d", int64(id)), "", "")
	if got.status != 200 || got.raw != made.raw {
		return fmt.Sprintf("get returned %d %s", got.status, got.raw)
	}
	page, _ := call("GET", "/items?limit=100", "", "")
	if page.status != 200 || !strings.Contains(page.raw, made.raw) {
		return fmt.Sprintf("list returned %d %s", page.status, page.raw)
	}
	if missing, _ := call("GET", "/items/999999999", "", ""); missing.status != 404 || errCode(missing) != "not_found" {
		return fmt.Sprintf("unknown item returned %d %s", missing.status, missing.raw)
	}
	if invalid, _ := call("POST", "/items", `{"name":""}`, ""); invalid.status != 422 || errCode(invalid) != "validation_failed" {
		return fmt.Sprintf("invalid body returned %d %s", invalid.status, invalid.raw)
	}
	if echoed, _ := call("GET", "/health", "", "smoke-rid"); echoed.rid != "smoke-rid" {
		return fmt.Sprintf("X-Request-ID was not echoed (got %q)", echoed.rid)
	}
	return ""
}

// waitReady polls /ready for up to ~30 s; "" once it answers 200.
func waitReady(exited <-chan struct{}) string {
	for i := 0; i < 60; i++ {
		select {
		case <-exited:
			return "server exited during startup"
		default:
		}
		if r, err := call("GET", "/ready", "", ""); err == nil && r.status == 200 {
			return ""
		}
		time.Sleep(500 * time.Millisecond)
	}
	return "/ready never became ready"
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: v2smoke <server command...>")
		os.Exit(2)
	}
	server := exec.Command(os.Args[1], os.Args[2:]...)
	server.Stdout, server.Stderr = os.Stdout, os.Stderr
	if err := server.Start(); err != nil {
		fmt.Fprintln(os.Stderr, "SMOKE FAIL: cannot start the server:", err)
		os.Exit(1)
	}
	exited := make(chan struct{})
	go func() { _ = server.Wait(); close(exited) }()
	problem := waitReady(exited)
	if problem == "" {
		problem = sequence()
	}
	_ = server.Process.Signal(os.Interrupt) // stop the server before exiting (os.Exit skips deferred calls)
	if problem != "" {
		fmt.Fprintln(os.Stderr, "SMOKE FAIL:", problem)
		os.Exit(1)
	}
	fmt.Println("SMOKE OK: image serves — /ready, /hello and the deep contract v2 sequence")
}
