#!/bin/bash

# Write .state/generated.yaml: the credentials the setup wizard generates or asks a customer
# for. Made once and kept, because data in Postgres is encrypted with appEncryptionKey.
#
# Usage: scripts/generate-values.sh

set -euo pipefail # no -x, it would trace the keys

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
state_dir="${repo_dir}/.state"
output="${state_dir}/generated.yaml"

if [[ -f "${output}" ]]; then
  exit 0
fi

umask 077
mkdir -p "${state_dir}"

# A made-up GCP service account. The key is real RSA, so the app can sign URLs with it, but
# Google has never seen it. token_uri is manifests/infra/fake-oauth.yaml.
private_key="$(openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 2>/dev/null \
  | awk '{ printf "%s\\n", $0 }')"
service_account="$(cat <<EOF
{
  "type": "service_account",
  "project_id": "encord-local",
  "private_key_id": "encord-local",
  "private_key": "${private_key}",
  "client_email": "encord-local@encord-local.iam.gserviceaccount.com",
  "client_id": "000000000000000000000",
  "auth_uri": "https://accounts.google.com/o/oauth2/auth",
  "token_uri": "http://fake-oauth.encord-app.svc.cluster.local:8080/token",
  "auth_provider_x509_cert_url": "https://www.googleapis.com/oauth2/v1/certs",
  "client_x509_cert_url": "https://www.googleapis.com/robot/v1/metadata/x509/encord-local"
}
EOF
)"

# Same formats as cord-backend/replicated/encord-platform/helm-value-generator.sh:
# base64 of 32 and 16 characters, and 40 characters.
encryption_key="$(openssl rand -hex 16 | tr -d '\n' | base64)"
encryption_nonce="$(openssl rand -hex 8 | tr -d '\n' | base64)"
jwt_token="$(openssl rand -hex 20)"

cat >"${output}.tmp" <<EOF
global:
  appSecrets:
    appEncryptionKey: "${encryption_key}"
    appEncryptionNonce: "${encryption_nonce}"
    appAuthJwtToken: "${jwt_token}"
  gcp:
    # The chart wants the JSON key base64-encoded.
    serviceAccountKey: "$(printf '%s' "${service_account}" | base64 | tr -d '\n')"
EOF
mv "${output}.tmp" "${output}"
