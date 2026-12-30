# B217 (EMA-305) — Anthropic workload identity federation, step 1: the probe client.
#
# A machine (client_credentials) client whose access token Anthropic exchanges for a short-lived API token
# (POST https://api.anthropic.com/v1/oauth/token, grant urn:ietf:params:oauth:grant-type:jwt-bearer). Keycloak is
# LAN-only, so the Anthropic issuer is registered with an INLINE JWKS (Anthropic never fetches this realm).
#
# The federation rule matches on two things, both fixed by this file:
#   - aud contains "https://api.anthropic.com" (the hardcoded audience mapper below; Anthropic's provider guides set
#     this audience, and without an audience matcher a rule matches any token the issuer signs);
#   - claims.azp == "anthropic-wif-probe" (Keycloak names the requesting client in azp).
# Keycloak's sub for a service account is the service-account user's UUID, known only after apply, so the rule does
# not depend on it.
#
# Probe only: it proves the exchange and whether each gateway can carry the token. The per-consumer clients
# (bifrost, litellm, mlflow-gateway) come after the probe settles the design.

resource "keycloak_openid_client" "anthropic_wif_probe" {
  realm_id  = keycloak_realm.weyland.id
  client_id = "anthropic-wif-probe"
  name      = "Anthropic WIF probe (B217)"
  enabled   = true

  access_type                  = "CONFIDENTIAL"
  service_accounts_enabled     = true  # client_credentials grant + a service-account user (machine identity)
  standard_flow_enabled        = false # no browser / auth-code flow
  direct_access_grants_enabled = false # no password grant
}

resource "keycloak_openid_audience_protocol_mapper" "anthropic_wif_probe_aud" {
  realm_id                 = keycloak_realm.weyland.id
  client_id                = keycloak_openid_client.anthropic_wif_probe.id
  name                     = "anthropic-api-audience"
  included_custom_audience = "https://api.anthropic.com"
  add_to_access_token      = true
  add_to_id_token          = false
}

output "anthropic_wif_probe_client_secret" {
  value     = keycloak_openid_client.anthropic_wif_probe.client_secret
  sensitive = true
}

# B217 production: Bifrost's own identity. The Console rule `bifrost-anthropic` matches this client's service-account
# sub and claims.azp == "bifrost-anthropic"; the token writer sidecar in the Bifrost pod (scripts/
# anthropic_wif_token_writer.py) fetches its token every minute. The probe client above goes once Bifrost has cut over.
resource "keycloak_openid_client" "bifrost_anthropic" {
  realm_id  = keycloak_realm.weyland.id
  client_id = "bifrost-anthropic"
  name      = "Bifrost Anthropic workload identity (B217)"
  enabled   = true

  access_type                  = "CONFIDENTIAL"
  service_accounts_enabled     = true
  standard_flow_enabled        = false
  direct_access_grants_enabled = false
}

resource "keycloak_openid_audience_protocol_mapper" "bifrost_anthropic_aud" {
  realm_id                 = keycloak_realm.weyland.id
  client_id                = keycloak_openid_client.bifrost_anthropic.id
  name                     = "anthropic-api-audience"
  included_custom_audience = "https://api.anthropic.com"
  add_to_access_token      = true
  add_to_id_token          = false
}

output "bifrost_anthropic_client_secret" {
  value     = keycloak_openid_client.bifrost_anthropic.client_secret
  sensitive = true
}
