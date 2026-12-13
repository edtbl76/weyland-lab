# Keycloak — the lab IdP / SSO (B1.1)

**What:** Keycloak is the single identity provider for every `*.weyland.lab` browser UI. One realm (`weyland`),
one operator user, and two ways apps consume it: **native OIDC** (the app speaks OpenID Connect itself —
Grafana, DataHub, Superset, GlitchTip, JupyterHub, Open-WebUI) and **forward-auth** (a Traefik gate in front of
apps that have no OIDC of their own — MLflow, NeoDash, Kiali, Ranger, Nessie, Cube, Gatekeeper Policy Manager,
…). Every gated UI ultimately bounces through here.

**Where:**
- UI / issuer: **https://keycloak.weyland.lab** (Keycloak IS the auth — its ingress carries **no** forward-auth
  middleware). Realm issuer: `https://keycloak.weyland.lab/realms/weyland`.
- Forward-auth host: **https://auth.weyland.lab** (the central callback for the forward-auth gate; see below).
- In-cluster: `keycloak.weyland.svc.cluster.local:8080` (HTTP — Traefik terminates TLS).
- Manifests: `k8s/keycloak/keycloak.yaml` (server) · `k8s/traefik-forward-auth/traefik-forward-auth.yaml`
  (the SSO gate). Secrets: the `*-secret.example.yaml` siblings (real Secrets created out-of-band, never committed).
- Realm + clients as code: `tofu/keycloak/` (`realm.tf`, `main.tf`, one `*.tf` per OIDC client). State in MinIO.
- **Creds:** bootstrap admin from `keycloak-secret` (`KC_BOOTSTRAP_ADMIN_USERNAME`/`_PASSWORD`); realm operator
  user `emangini` (password = the shared dev cred, [[lab-dev-credentials]]). See [[keycloak-sso-b1.1]].

## Architecture

Raw `Deployment` (chosen over Operator/Helm to fit the Argo raw-manifest pattern), `quay.io/keycloak/keycloak:26.1.0`,
ns `weyland`, `strategy: Recreate` (single instance on a shared DB — never race two pods on the schema/build).
Store = the shared **weyland-postgres** (`keycloak` DB); Postgres is **STRICT mTLS**, so the pod carries
`sidecar.istio.io/inject: "true"` — without the mesh sidecar the JDBC connection resets ([[postgres-strict-needs-mesh]]).
Runs `kc.sh start` in production/proxy mode: `KC_PROXY_HEADERS=xforwarded` + `KC_HTTP_ENABLED=true` (Traefik does
TLS), `KC_HOSTNAME=https://keycloak.weyland.lab`. Health + metrics on the **management port 9000** (`/health/ready`,
`/health/live`) — KC 25+ moved these off the HTTP port.

**The `weyland` realm + OIDC clients are code** (`tofu/keycloak/`, provider `keycloak/keycloak ~> 5.0`). OpenTofu
runs from **rogueone** against the live server (`admin-cli`, creds via env — nothing committed), TLS verified
against rogueone's system trust store (the mkcert root is installed there). State in MinIO (`s3.weyland.lab`,
`tofu-state`, key `keycloak/terraform.tfstate`).

## The two SSO patterns

**1. Native OIDC** — the app holds a client secret and does the auth-code dance itself. Each client is a
`keycloak_openid_client` (`access_type = CONFIDENTIAL`, `standard_flow_enabled = true`) with `valid_redirect_uris`
= the app's own callback (e.g. DataHub `https://datahub.weyland.lab/callback/oidc`, Grafana
`https://grafana.weyland.lab/login/generic_oauth`). `tofu apply` outputs the client secret (`sensitive`) which
drops into that app's k8s Secret. Pattern files: `tofu/keycloak/{grafana,datahub,superset,glitchtip,jupyterhub,open-webui}.tf`.

**Role mapping fails SILENTLY unless you make it strict.** Grafana mapped every SSO login to `Viewer` from the B1.1
cutover until 2026-09-28, although `role_attribute_path: "'Admin'"` was meant to make everyone Admin. Grafana's ini
reader strips a value's surrounding quotes, so the JMESPath became a field lookup for `Admin`, which returned
nothing, and Grafana quietly fell back to Viewer. Symptom: Explore links land on the home page, and the Grafana log
shows `Access denied … permissions="action:datasources:explore"`. Fixed with `role_attribute_path: "email && 'Admin'"`
(an expression that does not start and end with a quote) plus `role_attribute_strict: true`, so an unmappable login
is refused instead of downgraded. A role change applies at the user's NEXT login: sign out and back in. Check the
stored role from a copy of the DB (the image has no sqlite3):
```
kubectl -n monitoring cp -c grafana $(kubectl -n monitoring get pod -l app.kubernetes.io/name=grafana -o jsonpath='{.items[0].metadata.name}'):/var/lib/grafana/grafana.db /tmp/grafana.db && sqlite3 /tmp/grafana.db "select u.login, ou.role from org_user ou join user u on u.id=ou.user_id"
```
Apply the same check to any other app with a role expression: the failure looks like a permissions bug, not an SSO
bug.

**2. Forward-auth (auth-host mode)** — for UIs with no native OIDC. A single `traefik-forward-auth` Deployment
(`thomseddon/traefik-forward-auth:2`, ns `weyland`) is the **one** OIDC client for **all** gated subdomains:
- `AUTH_HOST=auth.weyland.lab` + `COOKIE_DOMAIN=weyland.lab` → **one** client, **one** redirect URI
  (`https://auth.weyland.lab/_oauth`), and the cookie is valid across every `*.weyland.lab` subdomain = SSO
  everywhere. The client (`tofu/keycloak/traefik-forward-auth.tf`) has exactly that one `valid_redirect_uri`.
- A Traefik `forwardAuth` **Middleware** (`weyland-traefik-forward-auth@kubernetescrd`) fronts each protected
  ingress in `weyland`. Traefik blocks cross-namespace middleware refs, so **every other namespace keeps its own copy**
  of the same name (argocd, data-mesh, gatekeeper-system, headlamp, istio-system for Kiali, minio, n8n, opencost,
  opensearch, woodpecker — the woodpecker one was hand-made until 2026-11-24 and is now in `woodpecker-http-lan.yaml`).
  **Each is a Chain (2026-11-24):** `traefik-forward-auth-https` (redirect to https) THEN `traefik-forward-auth-core`
  (the forwardAuth); `scripts/tests/write-surface-netpol.bats` fails if any copy is not. Over plain http the proxy builds `redirect_uri=http://auth.weyland.lab/_oauth`, which the client
  does not register, so `http://realm.weyland.lab` showed "We are sorry... Invalid parameter: redirect_uri" (Keycloak
  log: `invalid_redirect_uri`, `redirect_uri="http://..."`). Check either scheme:
  `curl -sk -D - -o /dev/null http://realm.weyland.lab/ | grep -i ^location` must point at `https://realm...`.
- **Logout:** hit `https://auth.weyland.lab/_oauth/logout` — it clears the forward-auth cookie **and** bounces to
  Keycloak's end-session endpoint (`LOGOUT_REDIRECT`) to kill the SSO session too (else the next app silently re-auths).

## The mkcert CA-bundle back-channel

`*.weyland.lab` uses a **mkcert** wildcard cert. Anything that talks to `keycloak.weyland.lab` over the
**back-channel** (server-to-server, no browser trust store) must trust that mkcert root:
- **forward-auth** mounts the `weyland-mkcert-ca` Secret and sets `SSL_CERT_FILE=/mkcert/rootCA.pem`. Go trusts
  *only* that one CA — fine, since Keycloak is its sole HTTPS target.
- **JVM apps** (e.g. DataHub frontend) need a full truststore = system `cacerts` **+** the mkcert root, built by an
  initContainer (`keytool -importcert … rootCA.pem`) and passed via `JAVA_TOOL_OPTIONS`. See [datahub.md](datahub.md).

If a back-channel client throws `PKIX`/`x509 unknown authority` reaching Keycloak, its truststore is missing the
mkcert root. (For OpenTofu on rogueone: `mkcert -install` to re-add the root to the system store.)

## Adding a new gated subdomain

For a **forward-auth** app (no Keycloak change needed — the one client already covers every subdomain):
1. DNS: add the subdomain to LAN DNS + your `/etc/hosts` (LAN-only lab); for in-cluster resolution add it to the
   `coredns-custom` ConfigMap ([[coredns-cluster-lan-resolution]]).
2. Ingress: TLS via `secretName: weyland-wildcard-tls`, and annotate the router:
   `traefik.ingress.kubernetes.io/router.middlewares: weyland-traefik-forward-auth@kubernetescrd`.
3. **If the app's namespace can't reference the `weyland` middleware** (some Traefik setups block the cross-ns ref,
   and apps that also need an https-upgrade chain it locally), create **local copies** of the `forwardAuth` (and
   `redirectScheme: https`) Middlewares in the app's namespace and chain them — see `k8s/gatekeeper/policy-manager.yaml`
   and `k8s/data-mesh/ranger.yaml` for the pattern.

For a **native-OIDC** app: add a `keycloak_openid_client` in `tofu/keycloak/<app>.tf` with the app's callback as
`valid_redirect_uris`, `tofu apply`, then wire the output client secret into the app's Secret + OIDC env.

## Common admin ops (on **mother**)

Read the bootstrap admin password:
```
kubectl -n weyland get secret keycloak-secret -o jsonpath='{.data.KC_BOOTSTRAP_ADMIN_PASSWORD}' | base64 -d; echo
```
Restart (config env change — Recreate rolls cleanly):
```
kubectl -n weyland rollout restart deploy/keycloak
```
Reconcile realm + clients from code. The script loads the MinIO keys from `scripts/.env` and the admin password from
`keycloak-secret` into the environment (nothing printed; B256, 2026-11-23). Plan first, then apply:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/keycloak-tofu.sh plan
```

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/keycloak-tofu.sh apply
```

Then wire any new confidential client's secret into its app's k8s Secret. The coding-agent clients (`claude-code`,
`opencode`, `codex`, B256) are public: no secret; each harness signs its person in with MCP OAuth
([shared-agent-memory.md § Governed writes](shared-agent-memory.md)).

## Session lifetime — 10h idle = 10h max (2026-10-05)

`realm.tf` sets `sso_session_idle_timeout = "10h"` and `sso_session_max_lifespan = "10h"` (they were the defaults,
30m / 10h): one sign-in per workday. **Why:** an app that keeps its OWN login longer than the Keycloak session (Open
WebUI: 4 weeks) refreshes its Keycloak token on first use after a break; past the 30-minute idle limit Keycloak answers
`invalid_grant: Token is not active`, the app drops the session and calls downstream with NO token — the MCP
gateway's `/mcp-memory` returned 401 and the chat model invented an answer. Idle = max ends a session only at the cap.
Realm-wide on purpose: a client's session cannot outlive the realm idle timeout. Apps that hold their own login must
expire it at the same 10h (Open WebUI: Admin Panel → Settings → Authentication → JWT Expiration = `10h`).

## Health and troubleshooting (B239, 2026-11-08)

Every browser login in the lab goes through Keycloak and `traefik-forward-auth`, so check both:

```bash
kubectl -n weyland get deploy keycloak traefik-forward-auth
```

The realm's public discovery document (what every OIDC client and forward-auth read; no login needed):

```bash
curl -s https://keycloak.weyland.lab/realms/weyland/.well-known/openid-configuration | python3 -c "import json,sys; print(json.load(sys.stdin)['issuer'])"
```

Expected: `https://keycloak.weyland.lab/realms/weyland`.

Keycloak's own readiness, on the management port inside the pod (the image has no curl, so bash's `/dev/tcp`):

```bash
kubectl -n weyland exec deploy/keycloak -- bash -c 'exec 3<>/dev/tcp/127.0.0.1/9000; printf "GET /health/ready HTTP/1.0\r\nHost: localhost\r\n\r\n" >&3; cat <&3' | grep -E 'HTTP/|"status"'
```

Expected: `HTTP/1.0 200 OK` and `"status": "UP"` (checked 2026-11-08, Keycloak 26.1.0).

| Symptom | Likely cause | Check and fix |
|---|---|---|
| every gated UI fails, the discovery `curl` fails | Keycloak down, or its database unreachable (Postgres is STRICT mTLS: the pod needs its sidecar) | `kubectl -n weyland logs deploy/keycloak --tail=200`; look for JDBC connection resets |
| discovery works, gated UIs loop or return 500 | `traefik-forward-auth`, or its back-channel trust (the mkcert CA bundle, above) | `kubectl -n weyland logs deploy/traefik-forward-auth --tail=100` |
| one OIDC app (Grafana, Superset, JupyterHub) fails, forward-auth apps work | that client's config or secret in the realm | the client in `tofu/keycloak/`; never edit it in the UI |
| logged out after about 10 hours | the session limit, by design | the section above |

Restarting Keycloak (`kubectl -n weyland rollout restart deploy/keycloak`) blocks every login until it is ready
again; existing forward-auth cookies keep working until they expire.

## Backup and restore — application-level rehearsal (B273, first run 2026-12-13)

Keycloak's state is the `keycloak` database in core Postgres; it rides in the nightly `pg_dumpall`
([dr.md](../dr.md) rows "Keycloak" and "Postgres — weyland core"). `scripts/pg-restore-drill.sh` proves the rows come
back; this proves Keycloak runs on them and still signs its own admin in:

[rogueone]
```
bash /home/edwardmangini/IdeaProjects/weyland/scripts/pg-app-restore-rehearsal.sh keycloak
```

It restores the `keycloak` database from the newest dump into a throwaway pod on mother (a Postgres sidecar on
127.0.0.1, the dump mounted read-only), starts the live image (by digest) on it with all traffic denied and **no
bootstrap admin**, then signs in to the `master` realm as the admin with the credentials in Secret `keycloak-secret`.
Only the restored rows can accept that sign-in. It compares realms, users, clients and every confidential client's
secret with live, and checks the restored `grafana` and `open-webui` client secrets against the Secrets sealed in git
(`monitoring/grafana-oauth`, `weyland/open-webui-oauth`), the mismatch a restore would otherwise show only as a failed
SSO login. Expect `REHEARSAL OK app=keycloak dump=<file> …` and exit 0; `REHEARSAL FAIL <step>: …` is exit 1, and
exit 2 means it could not run. `--break` empties the `credential` table and must print `REHEARSAL FAIL auth (401)`.
No credential or client secret is printed (secrets only as a 12-hex fingerprint). About 4 minutes.

## Gotchas

- **Meshed, or Postgres resets the JDBC connection.** The `sidecar.istio.io/inject` label is load-bearing
  ([[postgres-strict-needs-mesh]]).
- **`start` auto-builds providers on boot** (~30-60s slower start). If restart latency bites, bake a
  `kc.sh build` + `start --optimized` image (same note as MLflow).
- **KC 26 renamed the bootstrap-admin envs** `KEYCLOAK_ADMIN*` → `KC_BOOTSTRAP_ADMIN_*`.
- **Verify a freshly-created Secret round-trips** (base64-decode it) before restart — paste-mangling has injected
  invisible chars into other lab Secrets ([[feedback-verify-secret-after-create]]).
- **`http://` redirect downgrade** bites forward-auth apps whose own Tomcat ignores `X-Forwarded-Proto`
  (Ranger) — chain a `redirectScheme: https` Middleware **before** forward-auth so Keycloak sees an `https`
  `redirect_uri`. See [ranger.md](ranger.md).

## Links
- [[keycloak-sso-b1.1]] · [[postgres-strict-needs-mesh]] · [[coredns-cluster-lan-resolution]] ·
  [[lab-dev-credentials]] · [datahub.md](datahub.md) · [ranger.md](ranger.md) · [opentofu.md](opentofu.md)
