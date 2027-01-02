# Bifrost is the lab's only Anthropic egress, authenticated by workload identity federation

## Status

accepted

Date: 2026-12-29 (owner: "Let's give it a shot", to the design; "yes" to each phase through 2027-01-01)

## Context and Problem Statement

Bifrost, LiteLLM and the MLflow AI Gateway each held a never-expiring Anthropic API key (`ANTHROPIC_BIFROST_KEY`,
`ANTHROPIC_LITELLM_KEY`, `ANTHROPIC_MLFLOW_KEY`), sealed in git and loaded at startup. The item was raised after an
exposed-key notice: a leaked key stays valid until someone notices and revokes it. Anthropic's workload identity
federation exchanges a JWT from an issuer the organization trusts for an access token of at most the rule's lifetime
(600 s here), so nothing long-lived exists to leak. The question was how to move three different gateways onto it.

A probe (Keycloak client `anthropic-wif-probe`, 2026-12-29) showed what each gateway can do at its pinned version:
* **Bifrost v2.5.1** does federation natively (`anthropic_key_config.workload_identity`): it exchanges, caches and
  refreshes 120 s before expiry, re-reading the issuer's JWT from a file. Proven on a throwaway instance.
* **LiteLLM v1.95.1** sends an `sk-ant-oat` token as Bearer, but cannot perform the exchange and reads keys once at
  startup.
* **The MLflow 3.16.1 gateway** always sends `x-api-key`, and Anthropic refuses a federated token there (measured: 401).
  It does take a custom Anthropic base URL.

## Decision Drivers

* No long-lived Anthropic credential anywhere in the serving path.
* $0 and self-hosted: Keycloak is the issuer, though LAN-only (Anthropic accepts the signing key inline).
* No new always-on service on mother, the reason the item was once held for hardware.
* One place to see and cap Anthropic spend.
* Reversible in steps: each gateway can be moved and checked while the static keys still exist.

## Considered Options

* **Bifrost as the only Anthropic egress, on federation.** A sidecar in the Bifrost pod writes a fresh Keycloak JWT
  every 60 s. LiteLLM and the MLflow gateway call Bifrost's `/anthropic` route with their own Bifrost virtual keys.
* **A token broker for every gateway.** A service mints tokens and restarts LiteLLM and MLflow, or rewrites their
  stored keys, before each token expires.
* **Keep the static keys, with tighter spend caps and rotation.** No federation.

## Decision Outcome

Chosen option: **Bifrost as the only Anthropic egress, on federation.** It is the only option where every gateway
ends up with no Anthropic credential, and the only one of the three gateways that can refresh a token without a
restart is the one doing it. The sidecar (`scripts/anthropic_wif_token_writer.py`) is the whole broker. Anthropic
refuses a JWT whose `jti` it has already exchanged, and Bifrost waits for the file to change before it re-exchanges,
so the JWT is rewritten every minute. The sidecar has no probes, so a broken sidecar cannot take Bifrost out of its
Service; it reports through its metrics and the alert `AnthropicWIFTokenStale`.

Measured on the way:

| Check | Result |
|---|---|
| Probe exchange, token as `Authorization: Bearer` / as `x-api-key` | 200 / 401 |
| Refresh soak: 4 rounds 12 min apart (each past the 600 s lifetime) | 36 of 36 calls 200, every round a fresh exchange |
| Static `anthropic-env` key deleted from Bifrost (`purge-static`) | 4 of 4 calls 200, all served by `anthropic-wif` |
| LiteLLM `anthropic/*` and `claude-haiku` via Bifrost `/anthropic` (plain and streaming) | 200 |
| MLflow endpoint `anthropic-claude-haiku-4-5` via Bifrost with vk `mlflow-gateway` | 200 |
| The consumer virtual keys `mlflow-gateway`, `anthropic-model-watch`: Anthropic / OpenAI | 200 / 403 |
| Every path with the three static keys disabled in the Console (2026-12-30) | all 200; model watch 16 models |
| After the keys were removed from `.env` and both Secrets, and the gateways restarted (2027-01-01) | all 200; Bifrost log: `anthropic-wif` only |

A broker for every gateway was rejected: it is a new service with restart or rewrite logic per gateway, and
LiteLLM and MLflow would still each hold a live token. Keeping the static keys was rejected: caps bound the cost
of a leak, not the leak itself.

### Consequences

* Good, because no stored Anthropic key remains: the three keys were archived in the Console and removed from
  `scripts/.env`, `bifrost-provider-keys` and `litellm-secrets` (2027-01-01). The only secret left is the Keycloak
  client secret, which can mint a JWT only from inside the LAN (Keycloak is LAN-only), and the Console rule
  accepts only that client's JWTs.
* Good, because all Anthropic traffic shows in one request log and spend metric (Bifrost), per virtual key.
* Bad, because Bifrost is now a single point of failure for every Anthropic caller: when it is down, LiteLLM's
  Anthropic lanes and the MLflow endpoint fail too (they have no other route).
* Bad, because the Keycloak signing key is pasted inline in the Console. A Keycloak key rotation, or a Keycloak
  restore that brings a different key, breaks every exchange until the new key is pasted
  (`AnthropicWIFTokenStale` names the unregistered `kid`).
* Bad, because the Console objects (issuer, rule, service account) live outside the lab and are not backed up;
  their ids are sealed in `bifrost-anthropic-wif`, and re-creating them is a manual Console step.
* Bad, because `register_bifrost_providers.py` could undo the move: re-adding Anthropic would re-create a static
  key, and its `--purge` deletes `anthropic-wif`. Anthropic is removed from its map, and a test guards it.
* Neutral: OpenAI and the other providers keep static keys; federation is Anthropic-only.

**Revisit when:** LiteLLM or the MLflow gateway gains native workload identity (they could then leave Bifrost for
Anthropic), Bifrost drops or changes `workload_identity`, or another provider the lab uses offers federation.

## More Information

* Runbook: [docs/runbooks/mcp-gateway.md](../runbooks/mcp-gateway.md) § Anthropic workload identity, and
  [docs/runbooks/secrets-map.md](../runbooks/secrets-map.md).
* Backlog B217 (Linear EMA-305). Builds on B111 (Bifrost as the hosted-lane egress) and B223 (the Anthropic model watch).
