# Model Gateway (LiteLLM) + Model Catalog — runbook

**What:** a LAN **LiteLLM** proxy on mother/k3s that (1) fronts hosted-model providers behind one
OpenAI-compatible endpoint, and (2) is the platform's **use-case router (B111)** — 12 `wl-*` aliases, each a
primary model with a **server-side fallback chain** (the transparent failover Bifrost OSS gates behind its
Enterprise adaptive load-balancer — see [mcp-gateway.md](mcp-gateway.md)). Plus a Dagster `model_catalog` asset
that keeps a queryable lookup table of reachable models fresh every 6h.

**Anthropic model IDs** in `k8s/litellm/configmap.yaml` are checked by the deprecated-model guard (B223): CI fails on a
retired one, or one retiring within 30 days. When Anthropic emails a deprecation, follow
[model-deprecations.md](model-deprecations.md).

**Origin:** reframed from B26 (Hermes Claude brain). The Claude-subscription path was **declined** — using a
Claude Pro/Max subscription via a proxy is a ToS gray area, and a metered Anthropic API key wasn't wanted.
API-key providers (Gemini/OpenRouter free tiers) give strong models at $0 with no ToS issue, and stand up the
unified gateway that was always on the roadmap (`requirements-analysis.md` → "LiteLLM (future)").

- Manifests: `nodes/mother/lab/weyland-platform/k8s/litellm/` (+ that dir's `README.md`).
- Catalog asset: `services/weyland-dagster/weyland_pipeline/assets/model_catalog.py`; DDL
  `scripts/model-catalog-schema.sql`; schema doc `docs/concepts/data-schema.md`.
- Endpoint: `http://mother:30400/v1` (NodePort 30400) · UI `https://litellm.weyland.lab`.

---

## 1. Deploy the gateway (on mother)

Keys (both free): **Gemini** → aistudio.google.com/apikey (no billing — the Cloud project is just a
container) · **OpenRouter** → openrouter.ai/keys.

Create the secret from a file (avoids shell-wrapping the long keys):
```
nano /tmp/litellm.env
```
Three lines:
```
GEMINI_API_KEY=...
OPENROUTER_API_KEY=...
LITELLM_MASTER_KEY=<any random string the consumers present to the proxy>
```
```
kubectl delete secret litellm-secrets -n weyland --ignore-not-found
```
```
kubectl create secret generic litellm-secrets -n weyland --from-env-file=/tmp/litellm.env
```
```
shred -u /tmp/litellm.env
```
Apply the manifests:
```
kubectl apply -f configmap.yaml -f deployment.yaml -f service.yaml -f servicemonitor.yaml -f ingress.yaml -f prometheusrule.yaml
```
```
kubectl rollout status deploy/litellm -n weyland
```

## 1b. Use-case router — `wl-*` aliases + fallback chains (B111)

Clients send a **use-case alias** as the `model` and LiteLLM routes it to a primary, failing over down a
**server-side chain** on `network / 5xx / 429 / timeout`. Config: the `model_list` (primaries) +
`router_settings.fallbacks` (chains) in `k8s/litellm/configmap.yaml`. Visual: **[LLM Routing Map](../llm-routing-map.html)** (internal).

| Alias | Primary | Fallback chain (→ order) |
|---|---|---|
| `wl-default` / `wl-speed` | groq `gpt-oss-120b` (free) | → gemini-flash → anthropic *(speed: → cerebras → gemini)* |
| `wl-coding` | opencode-zen `kimi-k3` (funded, tools) | → anthropic → deepseek → groq |
| `wl-agentic` | anthropic `claude-haiku-4.5` (tools) | → openai → cerebras → gemini |
| `wl-rag` | ollama local `gpt-oss:20b`: local-FIRST, **not private** (B234: it falls back to hosted when Ollama is down; use `wl-private-rag` for a prompt that must stay on the LAN) | → groq → gemini |
| `wl-judge` | ollama local `qwen3:14b` (B222, 2026-10-22: the judge the MLflow gateway's held-out tests passed; was `qwen2.5:7b-operator`, which failed them). 4096-token window, so keep a judge prompt under ~16K chars | → groq → gemini |
| `wl-local` | ollama local `qwen2.5:7b-operator` (the operator's resident 32K build): the Realm's free-only brain (B222) | none: no fallback, so it never spends |
| `wl-reason` | ollama `qwen3:30b-a3b` (local) | → deepseek-reasoner → groq |
| `wl-search` | perplexity `sonar` (web) | → xai grok |
| `wl-big-oss` | openrouter `minimax-m3` | → groq |

**How it works.** Provider keys come from `envFrom: bifrost-provider-keys` (the shared sealed secret — reused, not
re-sealed). Self-hosted: ollama = `api_base: http://192.168.1.230:11434` (rogueone, no key); opencode-zen =
`openai/kimi-k3` + `api_base: https://opencode.ai/zen/v1`. Fallback rungs reference other `model_name`s — aliases
(`wl-default`=groq, `wl-agentic`=anthropic) are reused as rungs so the always-on-free tier is defined once. Each chain
**ends in a free rung** so it can never hard-fail; a dry paid provider (402/429) is **skipped by cost management**, not
an error — the router walks on.

```mermaid
sequenceDiagram
    participant C as Client
    participant L as LiteLLM router
    participant P as Primary (ollama gpt-oss:20b)
    participant F as Fallback (wl-default = groq)
    C->>L: POST /v1/chat/completions · model=wl-rag
    L->>P: try primary
    alt primary healthy
        P-->>L: 200
    else network / 5xx / 429 / timeout
        P--xL: error
        L->>F: walk configured chain
        F-->>L: 200
    end
    L-->>C: response (model group = wl-rag)
```

**Add / change a route.** Edit `model_list` (a primary) or `router_settings.fallbacks` (a chain) in
`configmap.yaml`, then **push → Argo sync** (LiteLLM is Argo-managed with `selfHeal:true`, so a direct `kubectl apply`
gets **reverted** — it must go through git). LiteLLM reads the config only at start, so in the same change bump the
pod-template annotation `weyland.lab/litellm-config-rev` in `deployment.yaml` (2026-10-22): Argo then rolls the pod
itself and no hand `kubectl rollout restart deploy/litellm` is needed.

**Demo / verify** (from inside the pod, using its own master key — never printed):
```
kubectl -n weyland exec -i deploy/litellm -- python - <<'PY'
import os, httpx
h={"Authorization":"Bearer "+os.environ["LITELLM_MASTER_KEY"]}
for m in ["wl-default","wl-coding","wl-rag","wl-search","wl-big-oss"]:
    r=httpx.post("http://localhost:4000/v1/chat/completions",headers=h,
      json={"model":m,"messages":[{"role":"user","content":"one word"}],"max_tokens":256},timeout=80)
    j=r.json(); print(m, r.status_code, j.get("model"),
        r.headers.get("x-litellm-model-api-base"))
PY
```
The `x-litellm-model-api-base` header reveals the **actual deployment** served (ollama `.230` vs `api.groq.com`, …).

**Prove a fallback fires** (force the primary to fail — note: `mock_testing_fallbacks` is a Python-Router hook, **not**
honored via the HTTP proxy, so drive the Router directly with the live config):
```
kubectl -n weyland exec -i deploy/litellm -- python - <<'PY'
import yaml, asyncio
from litellm import Router
cfg=yaml.safe_load(open("/etc/litellm/config.yaml"))
r=Router(model_list=cfg["model_list"], fallbacks=cfg["router_settings"]["fallbacks"])
out=asyncio.run(r.acompletion(model="wl-rag", messages=[{"role":"user","content":"hi"}],
    max_tokens=20, mock_testing_fallbacks=True))
print("served by:", out._hidden_params.get("api_base"))   # -> https://api.groq.com/... (wl-default rung)
PY
```

## 1c. Private lane — `wl-private-*` (B234)

A prompt sent to a `wl-private-*` alias **never leaves the lab's own hardware**. It is served by self-hosted Ollama on
an allowlisted LAN host, and when that host is down the call **fails** (HTTP 500 `APIConnectionError`) instead of
falling back to a hosted provider. The `wl-*` local lanes above are only local-FIRST: `wl-rag`, `wl-reason` and
`wl-judge` all fall back to hosted.

| Alias | Target | Fallback |
|---|---|---|
| `wl-private-rag` | ollama `gpt-oss:20b` on rogueone | none: fails closed |
| `wl-private-reason` | ollama `qwen3:30b-a3b` on rogueone | none: fails closed |

**Decisions (owner, 2026-10-29).** *Targets:* self-hosted Ollama only. No paid provider qualifies today: the bar is terms
that prohibit both training AND human review, and a commercial API that still allows limited retention / trust-and-safety
review fails the second half, so no provider terms are relied on (nothing to re-check when they change). The new GPU box
becomes the primary when it arrives, rogueone its private fallback. *`wl-rag`:* behaviour kept (local-first, hosted
fallback), label corrected — the RAG notebooks (`60_`, `61_`, `63_`) and the prompt-registry labels rely on that fallback.
*Keys:* LiteLLM virtual keys on core Postgres (§ 1d), because local calls never pass through Bifrost, so a Bifrost key
could neither scope nor attribute them; B217 (short-lived credentials) builds on this rather than repeating it.

**The guard.** `scripts/check-private-lanes.py` (CI repo-guards, `scripts/tests/private-lanes.bats`) fails the build if a
private alias targets anything but `ollama_chat/`/`ollama/` on a host in `scripts/ci/private-lane-hosts.yaml`, or can
reach a hosted model any other way: a `fallbacks` / `context_window_fallbacks` / `content_policy_fallbacks` rule to a
non-private alias, a router-wide `default_fallbacks` (it applies to every alias), a wildcard `model_name` that matches
`wl-private-*`, or a `model_group_alias`. A fallback to ANOTHER private alias is allowed. No private alias at all is
exit 2, not a pass.
```
python3 /home/edwardmangini/IdeaProjects/weyland/scripts/check-private-lanes.py /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/litellm/configmap.yaml
```

**Served locally** (rogueone; the key is read from `scripts/.env`, never printed):
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && curl -s -m 180 -H "Authorization: Bearer $LITELLM_API_KEY" -H 'Content-Type: application/json' -d '{"model":"wl-private-rag","max_tokens":200,"messages":[{"role":"user","content":"Reply with exactly: ok"}]}' http://192.168.1.243:30400/v1/chat/completions
```
A call loads that model on rogueone (`OLLAMA_MAX_LOADED_MODELS=1`), so the operator's model reloads on its next call.

**Failure modes, all closed.** A model swap that runs past the client timeout surfaces as an error, never a fallback
(there is none to take). LiteLLM is ONE replica, so a gateway outage also fails private requests closed. Valve-off test
and its recorded run: [demos/model-gateway.md § Private lane fails closed](../demos/model-gateway.md#private-lane-fails-closed-b234).
Verified 2026-10-30 with rogueone's Ollama stopped: both private aliases 500, Bifrost upstream requests over the window 0.

**Adding a host (the new GPU box).** Add its address to `scripts/ci/private-lane-hosts.yaml`, add its deployment to the
private alias in `configmap.yaml`, and make rogueone the private fallback (`{"wl-private-rag": ["wl-private-rag-rogueone"]}`),
then run the valve-off test. The fallback must name a model rogueone can hold (16 GB VRAM): a model bigger than that on
the new box needs a smaller model on the rogueone rung, or the backup is too slow to use.

## 1d. Per-app keys — LiteLLM virtual keys (B234)

An app gets its OWN key, scoped to the aliases it may call, with its own usage log and its own revocation, instead of
the shared master key. Virtual keys live in the `litellm` database on core Postgres (`DATABASE_URL` from SealedSecret
`weyland/litellm-db`); LiteLLM runs its Prisma migrations at start. LiteLLM is meshed for this (Postgres is STRICT mTLS).
Behaviour measured in Docker on the cluster's image digest (2026-10-29):

| Check | Result |
|---|---|
| key on an allowed alias | 200 |
| key on an alias outside its list | 403 `key not allowed to access model` |
| request-body `fallbacks: ["wl-default"]` on a private alias | 403, nothing sent hosted |
| `/key/info` · `/spend/logs` | spend + per-request tokens, by key alias; refused calls logged as failures |
| `/key/block` one key | that key 401, every other key unaffected |
| Postgres DOWN | master key + already-used keys keep working (scope still enforced); unknown keys 503; a block cannot be applied until the DB is back. Pod stays Ready (readinessProbe = `/health/liveliness`); `LiteLLMDatabaseDisconnected` fires after 5 min |

**Create the database + secret (owner, once).** One command: the password is generated, used and sealed without being
printed. Run it on **rogueone**: `kubeseal` reaches the controller from there and the repo checkout is there (mother has
no checkout at this path; the first attempt, 2026-10-30, created the role but could not write the sealed file). To
re-key an existing role, replace `CREATE ROLE litellm LOGIN PASSWORD '$LPW'; CREATE DATABASE litellm OWNER litellm;`
with `ALTER ROLE litellm WITH LOGIN PASSWORD '$LPW';` and restart LiteLLM after the new sealed file syncs.

[rogueone]
```
LPW="$(openssl rand -hex 24)" && kubectl -n weyland exec -i deploy/weyland-postgres -c postgres -- sh -c 'PGPASSWORD="$POSTGRES_PASSWORD" psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres' <<< "CREATE ROLE litellm LOGIN PASSWORD '$LPW'; CREATE DATABASE litellm OWNER litellm;" && kubectl -n weyland create secret generic litellm-db --from-literal=DATABASE_URL="postgresql://litellm:$LPW@weyland-postgres.weyland.svc.cluster.local:5432/litellm" --dry-run=client -o yaml | kubeseal --format yaml > /home/edwardmangini/IdeaProjects/weyland/nodes/mother/lab/weyland-platform/k8s/sealed-secrets/sealed/weyland__litellm-db.yaml; unset LPW
```
Commit + push the sealed file; Argo applies it and rolls LiteLLM.

**Mint an app's key (owner).** Generated inside the pod with its own master key, appended to `scripts/.env`, never
printed. For OJay Floyd (private lanes only):

[rogueone]
```
K="$(kubectl -n weyland exec deploy/litellm -c litellm -- python -c 'import os,json,urllib.request as u; r=u.Request("http://localhost:4000/key/generate",data=json.dumps({"key_alias":"ojay-floyd","models":["wl-private-rag","wl-private-reason"],"metadata":{"app":"ojay-floyd","issue":"B234"}}).encode(),headers={"Authorization":"Bearer "+os.environ["LITELLM_MASTER_KEY"],"Content-Type":"application/json"}); print(json.load(u.urlopen(r))["key"])')" && printf 'OJAY_FLOYD_LITELLM_KEY=%s\n' "$K" >> /home/edwardmangini/IdeaProjects/weyland/scripts/.env; unset K
```

**Check a key** (allowed alias 200, forbidden alias 403):

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && for m in wl-private-rag wl-default; do curl -s -o /dev/null -w "$m %{http_code}\n" -m 180 -H "Authorization: Bearer $OJAY_FLOYD_LITELLM_KEY" -H 'Content-Type: application/json' -d "{\"model\":\"$m\",\"max_tokens\":200,\"messages\":[{\"role\":\"user\",\"content\":\"Reply with: ok\"}]}" http://192.168.1.243:30400/v1/chat/completions; done
```

**Usage of one key** / **revoke one key** (inside the pod, master key never printed; `block` → `unblock` reverses it):

[rogueone]
```
kubectl -n weyland exec deploy/litellm -c litellm -- python -c 'import os,json,urllib.request as u; r=u.Request("http://localhost:4000/key/list?key_alias=ojay-floyd&return_full_object=true",headers={"Authorization":"Bearer "+os.environ["LITELLM_MASTER_KEY"]}); [print(k["key_alias"],k["spend"],k["models"],k.get("blocked")) for k in json.load(u.urlopen(r))["keys"]]'
```

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && kubectl -n weyland exec -i deploy/litellm -c litellm -- python -c 'import os,sys,json,urllib.request as u; r=u.Request("http://localhost:4000/key/block",data=json.dumps({"key":sys.stdin.read().strip()}).encode(),headers={"Authorization":"Bearer "+os.environ["LITELLM_MASTER_KEY"],"Content-Type":"application/json"}); print(u.urlopen(r).status)' <<< "$OJAY_FLOYD_LITELLM_KEY"
```

Unblock (the same command against `/key/unblock`):

[rogueone]
```
set -a && . /home/edwardmangini/IdeaProjects/weyland/scripts/.env && set +a && kubectl -n weyland exec -i deploy/litellm -c litellm -- python -c 'import os,sys,json,urllib.request as u; r=u.Request("http://localhost:4000/key/unblock",data=json.dumps({"key":sys.stdin.read().strip()}).encode(),headers={"Authorization":"Bearer "+os.environ["LITELLM_MASTER_KEY"],"Content-Type":"application/json"}); print(u.urlopen(r).status)' <<< "$OJAY_FLOYD_LITELLM_KEY"
```

Live 2026-10-30: `ojay-floyd` key blocked → its call 401 while another key on `wl-private-rag` and `wl-local` stayed 200;
unblocked → 200 again.

**Keys minted so far** (each its own alias, spend and revocation):

| Alias | Env var in `scripts/.env` | Lanes | For |
|---|---|---|---|
| `ojay-floyd` | `OJAY_FLOYD_LITELLM_KEY` | `wl-private-rag`, `wl-private-reason` | OJay Floyd (B234) |
| `sdd-selector` | `SDD_SELECTOR_LITELLM_KEY` | `wl-private-rag` | the SDD framework selector, `scripts/select_sdd_framework.py` (B86.1); minted 2026-11-02 with the command above (alias, lanes and env var changed), checked 200 / 403 |
| `dify` | `DIFY_LITELLM_KEY` | `wl-local`, `wl-private-rag`, `wl-private-reason`, `wl-judge` | Dify's model provider (B161): local lanes only, so it cannot spend (owner, 2026-12-06); minted 2026-12-06 with the command above, checked `wl-local` 200 / `wl-default` 403 |

## 2. Smoke tests (on mother)

Pull the master key from the secret (no placeholder):
```
MK=$(kubectl get secret litellm-secrets -n weyland -o jsonpath='{.data.LITELLM_MASTER_KEY}' | base64 -d)
```
Model list served by the gateway:
```
curl -s http://192.168.1.243:30400/v1/models -H "Authorization: Bearer $MK" | head -c 400; echo
```
A real completion through Gemini:
```
D='{"model":"gemini-flash","messages":[{"role":"user","content":"say hi in 3 words"}]}'
```
```
curl -s http://192.168.1.243:30400/v1/chat/completions -H "Authorization: Bearer $MK" -H "Content-Type: application/json" -d "$D" | head -c 500; echo
```
Confirm the scrape works (metrics target up):
```
kubectl exec -n monitoring "$(kubectl get pod -n monitoring -l app.kubernetes.io/name=prometheus -o name | head -1)" -c prometheus -- promtool query instant http://localhost:9090 'up{job="litellm"}'
```

## 2b. Backup and restore — application-level rehearsal (B273, first run 2026-12-13)

LiteLLM's virtual keys and spend logs are the `litellm` database in core Postgres, in the nightly `pg_dumpall`
([dr.md](../dr.md) row "Postgres — weyland core"); `config.yaml` is the ConfigMap in git. This proves the gateway runs
on the newest dump and still accepts its keys:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/pg-app-restore-rehearsal.sh litellm
```

It restores the `litellm` database into a throwaway pod on mother, starts the live image (by digest) with the live
ConfigMap and the master key from Secret `litellm-secrets`, no provider keys and all traffic denied, then lists every
key with the master key (`LITELLM_API_KEY` in `scripts/.env`) and calls `/key/info` with each per-app virtual key
(`OJAY_FLOYD_LITELLM_KEY`, `SDD_SELECTOR_LITELLM_KEY`, `DIFY_LITELLM_KEY`); key count, aliases, and each key's alias
and models must equal live. Expect `REHEARSAL OK app=litellm dump=<file> keys=3 … accepted=3 …` and exit 0.
`--break` empties `LiteLLM_VerificationToken` and must print `REHEARSAL FAIL facts: keys restored=0 live=3`. A new
per-app key belongs in that list (the script names them). About 3 minutes.

## 3. Cut-off valve (human-only; agent cannot reach it)

The valve lives on mother (k3s control plane) — no agent has kubectl, and `/mcp-act` doesn't expose it.
```
./valve.sh close     # scale to 0 — stops all off-LAN model calls (drops in-flight)
./valve.sh open      # scale to 1
./valve.sh status
```
**Is it open?** `./valve.sh status`. There is no longer an "egress enabled" alert: `LiteLLMEgressEnabled` fired the
whole time replicas > 0, and LiteLLM is the permanent agentic lane, so it was lit permanently — pure noise, removed
2026-09-25. Two alerts guard the $0 budget, and they **partition** paid egress (2026-10-02): **`BifrostSpendObserved`**
(> $1 in 24h through Bifrost — every `openai/` route LiteLLM sends there, which LiteLLM itself prices at $0) and
**`LiteLLMSpendObserved`** (> $1 in 24h on LiteLLM's **direct** provider routes that bypass Bifrost: `claude-haiku`,
`anthropic/*`, `gemini/*`, `gemini-pro`, `openrouter/*`). The old `LiteLLMSpendObserved` compared each series to $5 and
could not see the Bifrost-routed money, so it never fired while $12.44 was spent in 14 days.
`scripts/tests/litellm-routes.bats` guards the split: every `openai/` route must point at Bifrost.

## 4. ~~Wire Hermes (CT 104)~~ — RETIRED

Hermes was decommissioned on 2026-07-23 (CT 104 destroyed; [agent-hermes.md](agent-hermes.md) is kept for history).
The operator lane it held is now the B66 operator ([operator.md](operator.md)). There is nothing to wire here; the
section number is kept so the later sections' numbers stay stable.

---

## 5. Model catalog (Dagster asset, 6h)

Keeps the `model_catalog` table fresh: OpenRouter (free flag from pricing) + Gemini + local Ollama,
**replace-by-source** each run. Resilient: one source failing doesn't sink the others.

**Deploy the asset** (it's baked into the `weyland-dagster-user-code:local` image):
```
# [rogueone] ship the whole package dir (rsync -a preserves subdirs)
rsync -a services/weyland-dagster/weyland_pipeline emangini@mother:~/lab/weyland-platform/services/weyland-dagster/
rsync -a k8s/dagster/user-code.yaml emangini@mother:~/lab/weyland-platform/k8s/dagster/
```
```
# [mother] verify the shipped files BEFORE building (stale-source guard)
grep -c weyland_catalog_job ~/lab/weyland-platform/services/weyland-dagster/weyland_pipeline/schedules/__init__.py   # expect 3
cat ~/lab/weyland-platform/services/weyland-dagster/weyland_pipeline/__init__.py                                     # expect: from weyland_pipeline.definitions import defs
```
```
# [mother] build user-code image, import into k3s, apply env change, roll
cd ~/lab/weyland-platform/services/weyland-dagster
docker build -t weyland-dagster-user-code:local .
docker save weyland-dagster-user-code:local | sudo k3s ctr images import -
kubectl apply -f ~/lab/weyland-platform/k8s/dagster/user-code.yaml
kubectl rollout restart deploy/dagster-user-code -n weyland && kubectl rollout status deploy/dagster-user-code -n weyland
```
The `GEMINI_API_KEY` env on `dagster-user-code` reads from `litellm-secrets` (enables the Gemini source;
OpenRouter + Ollama need no key).

**Populate now + enable the schedule:**
```
kubectl exec -n weyland deploy/dagster-user-code -- dagster asset materialize --select model_catalog -m weyland_pipeline.definitions
```
This fills the catalog but is not recorded in Dagster (the CLI runs on a throwaway instance), so it does not reset
`weyland_catalog_job`'s watchdog budget; the schedule's first run does ([dagster.md](dagster.md#run-a-job-now)).
Then flip on `weyland_catalog_schedule` (cron `0 */6 * * *`) in the Dagster UI (Automation → Schedules).

**Query it** — counts per source:
```
kubectl exec -i -n weyland deploy/weyland-postgres -- psql -U weyland -d weyland -c "SELECT source, count(*), count(*) FILTER (WHERE free) AS free FROM model_catalog GROUP BY source;"
```
The guess-free list of **free OpenRouter** slugs you can pass through the gateway:
```
kubectl exec -i -n weyland deploy/weyland-postgres -- psql -U weyland -d weyland -c "SELECT model_id, context_length FROM model_catalog WHERE source='openrouter' AND free ORDER BY context_length DESC NULLS LAST;"
```
First populated run (2026-06-17): openrouter 336 (26 free) · gemini 37 (`free` stored NULL — free tier is
account-level) · ollama 6 (6 free).

---

## 6. Auxiliary lanes pinned local (Hermes safety, done 2026-06-17) — HISTORY

> Hermes was retired on 2026-07-23 and CT 104 destroyed, so the config and the `pct exec 104` check below no longer
> apply. Kept as the record of why background lanes were pinned local; the rule itself (nothing background leaves the
> LAN by default) still holds for today's agents.

Independent of the gateway but part of the same work: Hermes's `auxiliary.*` tasks defaulted to
`provider: auto`, which could route background calls (title-gen, etc.) off-LAN to Nous/cloud. Pinned the
text lanes (`title_generation`, `web_extract`, `compression`, `skills_hub`, `approval`) to the local Ollama
in `~/.hermes/config.yaml` so nothing background ever leaves the LAN:
```
    provider: custom
    model: qwen3-coder:30b
    base_url: http://192.168.1.230:11434/v1
    api_key: ollama
```
`vision` is the one unpinned lane (needs a local *vision* model). Verify no off-LAN auxiliary calls:
```
pct exec 104 -- bash -lc "journalctl -u hermes-gateway --no-pager -n 80 | grep -iE 'auxiliary|401|nous' || echo clean"
```

---

## Troubleshooting (gotchas hit during bring-up)

- **Pod `CrashLoopBackOff`, exit 137 (`OOMKilled`):** LiteLLM spikes on startup; 512Mi is too tight. The
  deployment sets `limits.memory: 2Gi`. Symptom: `kubectl describe pod … State: Terminated Reason: OOMKilled`.
- **`/metrics` scrape `up=0`, curl returns 401 "Malformed API Key":** with a `master_key` set, LiteLLM
  auth-gates `/metrics`. Fixed by `litellm_settings.require_auth_for_metrics_endpoint: false` (LAN-only) in
  `configmap.yaml`. The **gate-open alert needs no LiteLLM metrics** (uses kube-state-metrics), so it works
  regardless; only the spend alert depends on `/metrics`.
- **OpenRouter free model returns 429 "rate-limited upstream":** the *key works* (it routed to a provider);
  free pools are shared/flaky. Retry, pick another free slug (from the catalog query above), or add a little
  OpenRouter credit for priority.
- **Dagster user-code `ImportError` after deploy (e.g. `cannot import name 'weyland_catalog_job'`):**
  stale source — `rsync -a` preserves directory structure (no basename/parent-dir clobber), but rsync into
  an existing dir does NOT remove stale files unless you pass `--delete` or copy changed files by explicit
  path. So sync the whole `weyland_pipeline` dir with `rsync -a` and `grep`-verify on mother before
  building.

## Privacy / cost

Free tiers (Gemini free, OpenRouter `:free`) may log/train on prompts and are off-LAN — fine for lab
escalation, not for anything sensitive. Paid OpenRouter routes don't train but cost money — watch the
`LiteLLMSpendObserved` alert (direct `openrouter/*`) or `BifrostSpendObserved` (`wl-*` via Bifrost) and OpenRouter's
account credit limit.
