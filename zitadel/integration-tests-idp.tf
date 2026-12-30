# The identity provider that cord-backend's zitadel-integration-tests play themselves, on the
# host. scripts/auth.sh adds this file to the template's, which only know one provider.
resource "zitadel_org_idp_oidc" "integration_tests" {
  org_id = resource.zitadel_org.customer.id

  name          = "Integration tests"
  client_id     = "mock-oidc-client-id"
  client_secret = "mock-oidc-client-secret"
  issuer        = "http://host.docker.internal:56789"
  scopes        = ["openid", "profile", "email"]

  is_id_token_mapping = true
  is_linking_allowed  = true
  is_creation_allowed = true
  is_auto_creation    = true
  is_auto_update      = true
}

resource "local_file" "integration_tests_idp_id" {
  content  = resource.zitadel_org_idp_oidc.integration_tests.id
  filename = "credentials/integration-tests-idp-id"
}
