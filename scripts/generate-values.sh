#!/bin/bash

# Write .state/generated.yaml: the credentials the setup wizard generates or asks a customer
# for. Made once and kept, because data in Postgres is encrypted with appEncryptionKey.
#
# Usage: scripts/generate-values.sh

set -euo pipefail # no -x, it would trace the keys

source "$(dirname "$0")/lib.sh"

# A made-up GCP service account. The key is real RSA, so the app can sign URLs with it, but
# Google has never seen it. token_uri is the fake-gcp-token-server pod in charts/encord-backfills.
gcp_service_account() {
  local private_key
  private_key="$(openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 2>/dev/null)"

  # The key goes to jq on stdin, to stay out of the process list.
  jq -Rs --arg token_uri "http://fake-gcp-token-server.${namespace}.svc.cluster.local:8080/token" '{
    type: "service_account",
    project_id: "encord-local",
    private_key_id: "encord-local",
    private_key: .,
    client_email: "encord-local@encord-local.iam.gserviceaccount.com",
    client_id: "000000000000000000000",
    auth_uri: "https://accounts.google.com/o/oauth2/auth",
    token_uri: $token_uri,
    auth_provider_x509_cert_url: "https://www.googleapis.com/oauth2/v1/certs",
    client_x509_cert_url: "https://www.googleapis.com/robot/v1/metadata/x509/encord-local"
  }' <<<"${private_key}"
}

# random_base64 <length>: base64 of that many random characters.
random_base64() {
  openssl rand -hex "$(($1 / 2))" | tr -d '\n' | base64
}

main() {
  if [[ -f "${generated_values}" ]]; then
    return
  fi

  step "Generating credentials"
  umask 077
  mkdir -p "${state_dir}"

  # The formats of cord-backend/replicated/encord-platform/helm-value-generator.sh.
  local encryption_key encryption_nonce jwt_token service_account
  encryption_key="$(random_base64 32)"
  encryption_nonce="$(random_base64 16)"
  jwt_token="$(openssl rand -hex 20)"
  service_account="$(gcp_service_account | base64 | tr -d '\n')"

  # Moved into place once complete, so that a failure leaves no half-written file.
  cat >"${generated_values}.tmp" <<YAML
global:
  appSecrets:
    appEncryptionKey: "${encryption_key}"
    appEncryptionNonce: "${encryption_nonce}"
    appAuthJwtToken: "${jwt_token}"
  gcp:
    # The chart wants the JSON key base64-encoded.
    serviceAccountKey: "${service_account}"
YAML
  mv "${generated_values}.tmp" "${generated_values}"
}

main
