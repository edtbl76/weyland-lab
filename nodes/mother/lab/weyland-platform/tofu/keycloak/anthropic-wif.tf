# B217 (EMA-305): Anthropic workload identity federation.
#
# Bifrost's own identity. A machine (client_credentials) client whose access token Anthropic exchanges for a
# short-lived API token (POST https://api.anthropic.com/v1/oauth/token, grant urn:ietf:params:oauth:grant-type:jwt-bearer).
# Keycloak is LAN-only, so the Anthropic issuer is registered with an INLINE JWKS (Anthropic never fetches this realm).
#
# The Console rule `bifrost-anthropic` matches:
#   - aud contains "https://api.anthropic.com" (the hardcoded audience mapper below; without an audience matcher a rule
#     matches any token the issuer signs);
#   - this client's service-account sub and claims.azp == "bifrost-anthropic" (Keycloak names the requesting client in azp).
# The token writer sidecar in the Bifrost pod (scripts/anthropic_wif_token_writer.py) fetches its token every minute.
#
# The probe client `anthropic-wif-probe` that proved the exchange was removed once Bifrost had cut over and the
# static keys were disabled (2026-12-31); its Console rule and service account went with it.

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
