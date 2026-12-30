#!/bin/bash

# Set up Zitadel for the Encord app: the on-prem template's OpenTofu files, minus the part that
# finds an EKS or AKS cluster to write the secrets to. kubectl writes them here instead.
# Safe to run again.
#
# Usage: ENCORD_VERSION=2.74.0 scripts/auth.sh path/to/encord-on-prem-template/<worktree> [cord-backend charts]

set -euo pipefail # no -x, it would trace credentials

source "$(dirname "$0")/lib.sh"

template_dir="${1:?path to an encord-on-prem-template checkout}/auth_configuration/initial-auth-setup"
charts_dir="${2:-}"
tofu_image="ghcr.io/opentofu/opentofu:1.10.7" # the version the template uses
plugins_dir="${state_dir}/auth/plugins"

# Sets work_dir: one directory per Zitadel instance, so that a new cluster does not meet the
# old OpenTofu state.
prepare_work_dir() {
  local key key_id
  key="$(secret_value iam-admin iam-admin.json)" \
    || die "no secret iam-admin. Zitadel only creates that user on its first start, see" \
      "values/encord-app-dependencies.yaml"
  key_id="$(jq -er .keyId <<<"${key}")"

  work_dir="${state_dir}/auth/${key_id}"
  mkdir -p "${work_dir}" "${plugins_dir}"
  printf '%s' "${key}" >"${work_dir}/service-account.json"
}

copy_template() {
  # The markers wrap each cloud's own providers. The template's generator normally resolves them.
  local file
  for file in main.tf variables.tf outputs.tf; do
    sed '/<!-- BEGIN provider:/,/<!-- END provider:/d' "${template_dir}/${file}" >"${work_dir}/${file}"
  done

  cp "${repo_dir}/zitadel/"*.tf "${work_dir}/"

  # idp_oidc and idp_saml are the fake servers in charts/encord-backfills.
  # cloud_provider, aws_region and eks_cluster_name only satisfy the variables' validation.
  cat >"${work_dir}/terraform.tfvars" <<TFVARS
customer_name            = "Encord-Local"
zitadel_domain           = "auth.${base_domain}"
zitadel_port             = 443
encord_platform_urls     = ["https://app.${base_domain}"]
internal_tool_urls       = ["encord-internal-tool-api"]
service_account_key_file = "service-account.json"
app_namespace            = "${namespace}"
cloud_provider           = "aws"
aws_region               = "unused"
eks_cluster_name         = "unused"
idp_oidc = {
  name          = "Fake OIDC"
  client_id     = "zitadel"
  client_secret = "encord-local"
  issuer        = "https://oidc.${base_domain}"
}
idp_saml = {
  name         = "Fake SAML"
  metadata_url = "https://saml.${base_domain}/module.php/saml/idp/metadata"
}
TFVARS
}

# In a container because on macOS OpenTofu ignores SSL_CERT_FILE and so rejects our CA.
run_tofu() {
  step "Setting up Zitadel"
  docker run --rm \
    --add-host "auth.${base_domain}:host-gateway" \
    --add-host "saml.${base_domain}:host-gateway" \
    -v "${work_dir}:/work" -w /work \
    -v "${plugins_dir}:/plugins" -e TF_PLUGIN_CACHE_DIR=/plugins \
    -v "${wildcard_cert}:/wildcard.crt:ro" \
    --entrypoint sh "${tofu_image}" -euc '
      cat /etc/ssl/certs/ca-certificates.crt /wildcard.crt >/tmp/ca.crt
      export SSL_CERT_FILE=/tmp/ca.crt
      tofu init -input=false -no-color
      tofu apply -input=false -no-color -auto-approve'
}

# apply_secret <name> <kubectl create secret arguments...>
apply_secret() {
  kubectl -n "${namespace}" create secret generic "$@" --dry-run=client -o yaml \
    | kubectl apply --server-side --force-conflicts -f -
}

write_secrets() {
  step "Writing the login secrets"
  local credentials="${work_dir}/credentials"
  local client_id
  client_id="$(jq -er .encord_platform_client_id "${credentials}/identifiers.json")"

  apply_secret zitadel-creds \
    --from-file="${credentials}/auth-api-app.json" \
    --from-file="${credentials}/identifiers.json" \
    --from-file="${work_dir}/service-account.json"
  apply_secret zitadel-integration-tests --from-file=idp-id="${credentials}/integration-tests-idp-id"
  apply_secret zitadel-frontend-client --from-literal="encord-client-id=${client_id}"
}

# The SAML server only answers services it knows, so give it Zitadel's metadata: its address
# and the certificate it signs with. A customer's admin does this by hand.
register_zitadel_in_saml_server() {
  step "Registering Zitadel in the fake SAML server"
  local idp_id
  idp_id="$(jq -er '.sso_idps[] | select(.type == "saml") | .id' "${work_dir}/credentials/identifiers.json")"
  curl -sS --fail-with-body --cacert "${wildcard_cert}" -o "${work_dir}/zitadel-saml.xml" \
    "https://auth.${base_domain}/idps/${idp_id}/saml/metadata"

  kubectl -n "${namespace}" create configmap fake-saml-server-sp \
    --from-file=zitadel.xml="${work_dir}/zitadel-saml.xml" --dry-run=client -o yaml \
    | kubectl apply -f -
  restart deployment/fake-saml-server
}

main() {
  if [[ ! -f "${template_dir}/main.tf" ]]; then
    die "${template_dir}/main.tf not found. Set TEMPLATE to an encord-on-prem-template checkout"
  fi

  umask 077
  prepare_work_dir
  copy_template
  run_tofu
  write_secrets
  register_zitadel_in_saml_server
  # The chart copies the client ID into the frontend's config.
  "${repo_dir}/scripts/install.sh" --app-only ${charts_dir:+"${charts_dir}"}
  restart_app
}

main
