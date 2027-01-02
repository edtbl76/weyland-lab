# Flow — Anthropic through Bifrost on workload identity (B217)

Bifrost is the lab's only Anthropic egress, and it holds no Anthropic key. A sidecar in the Bifrost pod
(`anthropic-wif-token`) writes a fresh Keycloak JWT to a memory volume every 60 s. Bifrost's key `anthropic-wif`
trades that JWT at Anthropic for a token of at most 600 s and renews it 120 s before it expires. LiteLLM and the MLflow
gateway reach Anthropic only through Bifrost's `/anthropic` route, each with its own virtual key. Operate:
[runbooks/mcp-gateway.md](../runbooks/mcp-gateway.md) § Anthropic workload identity. Decision:
[ADR-0024](../adr/0024-bifrost-is-the-only-anthropic-egress-on-workload-identity.md).

## The token loop (every 60 s, whether or not traffic flows)

```mermaid
sequenceDiagram
    participant W as Sidecar anthropic-wif-token
    participant KC as Keycloak (realm weyland)
    participant F as File /var/run/secrets/anthropic-wif/token
    participant P as Prometheus
    W->>KC: client_credentials, client bifrost-anthropic (secret from bifrost-anthropic-wif)
    KC-->>W: RS256 JWT, 300 s, a new jti each time
    alt JWT fails its checks (iss, aud, kid in EXPECTED_KIDS, jti, exp) or Keycloak refuses
        W-->>P: failure counter up, nothing written
        P-->>P: AnthropicWIFTokenStale after 5 min
    else JWT valid
        W->>F: write it atomically
        W-->>P: writes counter up, token age reset
    end
```

## A call (LiteLLM shown; MLflow and the model watch the same, each with its own virtual key)

```mermaid
sequenceDiagram
    participant L as LiteLLM (anthropic/*, claude-haiku)
    participant B as Bifrost /anthropic
    participant F as Token file
    participant A as Anthropic
    L->>B: /anthropic/v1/messages, x-api-key = virtual key realm-llm
    alt no virtual key, or one not allowed Anthropic
        B-->>L: 401 / 403, nothing leaves the lab
    else key allowed
        alt cached Anthropic token has more than 120 s left
            B->>A: /v1/messages, Authorization Bearer sk-ant-oat01 token
        else token missing or near expiry
            B->>F: read the JWT (waits for it to change if this jti was already used)
            B->>A: POST /v1/oauth/token, jwt-bearer grant, rule bifrost-anthropic
            alt Anthropic refuses (unregistered kid, reused jti, rule mismatch)
                A-->>B: 401 Authentication failed (reason in the Console history)
                B-->>L: error, no fallback key exists
            else accepted
                A-->>B: token, at most 600 s
                B->>A: /v1/messages with the new token
            end
        end
        A-->>B: response
        B-->>L: response, logged with key anthropic-wif and the virtual key
    end
```
