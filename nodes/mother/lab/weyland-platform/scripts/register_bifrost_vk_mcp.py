#!/usr/bin/env python3
"""Virtual-key → MCP-client scoping through Bifrost's API (B203) — GitOps-durable source of truth.

Replaces `attach_bifrost_vk_mcp.py`, which wrote `config.db` directly and then needed a Bifrost restart because the
v1.6.7 API could not attach a runtime-registered client ("failed to get MCP client: not found"). On v2.2.6,
`PUT /api/governance/virtual-keys/{id}` takes `mcp_configs: [{mcp_client_name, tools_to_execute}]`, resolves the client
by NAME and reloads the key in memory, so the change applies live (proven 2026-10-09 on a throwaway key: `/mcp` went
0 → 2 → 0 tools with no restart). Run:
    kubectl -n weyland exec -i deploy/weyland-guard -- env BIFROST_URL=http://bifrost.weyland.svc.cluster.local:8080 python - < scripts/register_bifrost_vk_mcp.py

`SCOPING` below is the source of truth (scope by USE, not per agent): coding agents get the dev/coding tool surface,
the operator gets drawing/security plus read-only shared memory, chat-eval stays toolless, and agents-read (B209,
unattended agents) gets reads only, and ship-txn (the ship's MCP check) gets one read tool. Keys not named here (e.g.
`realm-llm`) are never touched. Per key it compares the live grants with the desired set and PUTs only on a difference;
a PUT carries the key's WHOLE set (Bifrost replaces it; existing rows keep their ids), then the key is read back.
Fails (exit 1) on a missing key, a desired client that is not registered (run register_bifrost_mcp_clients.py first —
never drop a grant silently), a rejected PUT or a read-back that does not match. Runbook: docs/runbooks/mcp-gateway.md.
"""
import os
import sys

BASE_ENV = "BIFROST_URL"   # required, passed by the runbook command; no default, so a missing URL fails loudly
# B182 (2026-10-03): Agent_Memory — the shared memory's tools straight to Basic Memory. B256 (2026-11-23, owner: A
# strict): NO key holds them. Reads and writes go through the governed gateway (/mcp-memory: each harness signed in as
# its person; reads can never name another project, so a person's own notes stay private). MEMORY_READ stays the
# compositor's allowlist reference only.
MEMORY_READ = ["search_notes", "read_note", "view_note", "read_content", "build_context", "recent_activity",
               "list_directory", "search", "fetch"]
# B209 (2026-10-14): GitHub's read-only tools, for the unattended key. Listed explicitly; '*' would include every write.
GITHUB_READ = ["get_commit", "get_file_contents", "get_label", "get_latest_release", "get_me", "get_release_by_tag",
               "get_tag", "get_team_members", "get_teams", "issue_read", "list_branches", "list_commits",
               "list_issue_fields", "list_issue_types", "list_issues", "list_pull_requests", "list_releases",
               "list_repository_collaborators", "list_tags", "pull_request_read", "search_code", "search_commits",
               "search_issues", "search_pull_requests", "search_repositories", "search_users"]
HUGGING_FACE_READ = ["hub_repo_search", "hub_repo_details", "hf_whoami"]
# B192 (2026-11-11): Jam (jam.dev UI-bug captures) — READ tools only, listed explicitly. The server's own instructions tell
# agents to post a comment on the Jam, and its 40 tools include comment/update/delete/feedback, so '*' is never granted.
JAM_READ = ["getDetails", "getConsoleLogs", "getNetworkRequests", "getUserEvents", "getEvents", "getMetadata",
            "getScreenshots", "getFrames", "analyzeVideo", "getVideoTranscript", "getVideoChapters", "searchJams",
            "listJams", "listFolders", "listMembers"]
# VK name -> the MCP clients (by name) it may use. An entry is a client name (all its tools) or (name, [tools]).
SCOPING = {
    "coding-agents": ["weyland_fleet", "Context7", "Hugging_Face", "Linear", "Perplexity", "Playwright", "GitHub_Remote",
                      ("Jam", JAM_READ)],
    "operator":      ["Excalidraw", "Malwarebytes"],   # the operator recalls through /mcp-fleet (governed), not here
    "chat-eval":     [],   # explicitly toolless
    # B209: UNATTENDED agents (realm-of-agents): no human approves their tool calls, so the key holds no write. No
    # Playwright (it runs inside the Bifrost pod and can POST anywhere in-cluster), no Linear, read-only GitHub, memory
    # and Hugging Face. The interactive harnesses keep `coding-agents`, where a person approves each call.
    "agents-read":   ["weyland_fleet", "Context7", "Perplexity", ("GitHub_Remote", GITHUB_READ),
                      ("Hugging_Face", HUGGING_FACE_READ)],   # memory: none (the Realm declares no memory tool)
    # B161 (2026-12-06): Dify's canvas. A published Dify workflow runs with no person approving each call, so the
    # agents-read rule: no write anywhere, and no Perplexity (paid) or memory. Owner-approved: fleet reads, Context7,
    # GitHub read tools. Dify's models come from LiteLLM (its own key), never through this one.
    "dify":          ["weyland_fleet", "Context7", ("GitHub_Remote", GITHUB_READ)],
    # 2026-10-16: the ship's end-to-end MCP transaction (scripts/ship-images.sh txn_bifrost_fleet). ONE read-only tool,
    # so the key in rogueone's scripts/.env can list namespaces and nothing else. It proves the path agents use:
    # Bifrost -> compositor -> a backing server (a compositor ship strands Bifrost's session until Bifrost restarts).
    "ship-txn":      [("weyland_fleet", ["k8s_namespaces_list"])],
}
ALL_TOOLS = ["*"]


def _get(client, path, key):
    resp = client.get(path, params={"limit": 1000})
    if resp.status_code != 200:
        raise SystemExit(f"GET {path} {resp.status_code} (is BIFROST_SETUP_TOKEN set?): {resp.text[:200]}")
    body = resp.json()
    rows = body.get(key) or []
    if body.get("total_count", len(rows)) > len(rows):
        raise SystemExit(f"GET {path} returned {len(rows)} of {body.get('total_count')} — refusing a partial reconcile")
    return rows


def desired(vk_name: str) -> dict:
    """{client name: sorted tools} for one key."""
    out = {}
    for entry in SCOPING[vk_name]:
        name, tools = (entry, ALL_TOOLS) if isinstance(entry, str) else entry
        out[name] = sorted(tools)
    return out


def live(vk: dict) -> dict:
    return {(c.get("mcp_client") or {}).get("name"): sorted(c.get("tools_to_execute") or [])
            for c in vk.get("mcp_configs") or []}


def _body(vk: dict, want: dict) -> dict:
    row_ids = {(c.get("mcp_client") or {}).get("name"): c.get("id") for c in vk.get("mcp_configs") or []}
    configs = []
    for entry in SCOPING[vk["name"]]:
        name = entry if isinstance(entry, str) else entry[0]
        cfg = {"mcp_client_name": name, "tools_to_execute": want[name]}
        if row_ids.get(name) is not None:
            cfg["id"] = row_ids[name]
        configs.append(cfg)
    return {"mcp_configs": configs}


def reconcile(client):
    """Return (report lines, exit code)."""
    registered = {(c.get("config") or {}).get("name") for c in _get(client, "/api/mcp/clients", "clients")}
    keys = {v.get("name"): v for v in _get(client, "/api/governance/virtual-keys", "virtual_keys")}
    lines, rc = [], 0
    for vk_name in SCOPING:
        vk = keys.get(vk_name)
        if vk is None:
            lines.append(f"{vk_name}: MISSING — no such virtual key"); rc = 1; continue
        want = desired(vk_name)
        unregistered = sorted(n for n in want if n not in registered)
        if unregistered:
            lines.append(f"{vk_name}: NOT WRITTEN — client(s) not registered: {', '.join(unregistered)} "
                         "(run register_bifrost_mcp_clients.py first)"); rc = 1; continue
        if live(vk) == want:
            lines.append(f"{vk_name}: unchanged ({len(want)} client(s))"); continue
        resp = client.put(f"/api/governance/virtual-keys/{vk['id']}", json=_body(vk, want))
        if resp.status_code >= 300:
            lines.append(f"{vk_name}: PUT {resp.status_code} {resp.text[:200]}"); rc = 1; continue
        after = {v.get("name"): v for v in _get(client, "/api/governance/virtual-keys", "virtual_keys")}.get(vk_name)
        if after is None or live(after) != want:
            lines.append(f"{vk_name}: read-back mismatch — stored {live(after or {})}"); rc = 1; continue
        lines.append(f"{vk_name}: updated → {', '.join(want) or '(no clients)'}")
    return lines, rc


def main():
    base = os.getenv(BASE_ENV) or ""
    if not base:
        raise SystemExit(f"{BASE_ENV} is not set (see the run command in this script's docstring)")
    import httpx

    headers = {"X-Bifrost-Setup-Token": os.environ["BIFROST_SETUP_TOKEN"]} if os.getenv("BIFROST_SETUP_TOKEN") else {}  # B202: v2.2.6+ setup lock (auth off)
    with httpx.Client(base_url=base, timeout=30, headers=headers) as client:
        lines, rc = reconcile(client)
    print("\n".join(lines))
    sys.exit(rc)


if __name__ == "__main__":
    main()
