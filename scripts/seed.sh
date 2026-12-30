#!/bin/bash

# Create the first user in Zitadel, and the first organisation in Encord with that user as
# admin. Then three organisations that log in with SSO. Safe to run again.
#
# Usage: scripts/seed.sh path/to/encord-on-prem-template/<worktree>

set -euo pipefail # no -x, it would trace credentials

source "$(dirname "$0")/lib.sh"

onboard_script="${1:?path to an encord-on-prem-template checkout}/onboard_onprem_first_org.py"
email="${SEED_EMAIL:-demo@${base_domain}}" # also the Zitadel username: the app logs in with that
password="${SEED_PASSWORD:-Local-User-1!}" # 12+ characters, upper, lower, digit and symbol

# What the template's README sets for GCP.
org_preferences='{
  "API_KEYS_PER_SERVICE_ACCOUNT_ALLOWANCE": 99,
  "SERVICE_ACCOUNTS_ALLOWANCE": 99,
  "DO_NOT_TRACK_ORG": true,
  "GCP_SERVICE_ACCOUNT": "encord-local@encord-local.iam.gserviceaccount.com",
  "INDEX_PREMIUM": true,
  "ACTIVE_ENABLED": true,
  "USER_ACTIVE_ACCESS": true
}'

# The token goes to curl in a file, to stay out of the process list.
zitadel_login() {
  tmp="$(mktemp -d)"
  trap 'rm -rf "${tmp}"' EXIT
  local token
  token="$(secret_value iam-admin-pat pat)"
  printf 'header = "Authorization: Bearer %s"\n' "${token}" >"${tmp}/curl.conf"
}

# zitadel_post <path>, with the JSON body on stdin
zitadel_post() {
  curl -sS --fail-with-body -K "${tmp}/curl.conf" --cacert "${wildcard_cert}" \
    -H 'Content-Type: application/json' -d @- "https://auth.${base_domain}$1"
}

# Prints the user's ID, or nothing if there is no such user.
find_user() {
  jq -n --arg org "${zitadel_org}" --arg email "${email}" '{
    queries: [
      {organizationIdQuery: {organizationId: $org}},
      {userNameQuery: {userName: $email}}
    ]
  }' | zitadel_post /v2/users | jq -r '.result[0].userId // empty'
}

create_user() {
  jq -n --arg org "${zitadel_org}" --arg email "${email}" --arg password "${password}" '{
    username: $email,
    organization: {orgId: $org},
    profile: {givenName: "Demo", familyName: "Local"},
    email: {email: $email, isVerified: true},
    password: {password: $password, changeRequired: false}
  }' | zitadel_post /v2/users/human | jq -er .userId
}

# onboard <organisation> <email domain> <preferences> [script arguments...]: run the template's
# script in the api-server pod. Users of the domain join the organisation when they log in.
onboard() {
  local org_name="$1" domain="$2" preferences="$3"
  shift 3

  step "Creating the organisation ${org_name}"
  local pod=deploy/encord-app-api-server
  kubectl -n "${namespace}" exec -i "${pod}" -- sh -c 'cat >/tmp/onboard.py' <"${onboard_script}"
  kubectl -n "${namespace}" exec "${pod}" -- dotenvx run -q -f /secrets/.env.onprem -- \
    env DB_NAME=postgres DB_PORT=5432 DB_SSLMODE=disable python3 /tmp/onboard.py \
    --org-name="${org_name}" \
    --domain="${domain}" \
    --create-sa \
    --enable-flag=PER_ORG_GCP_SERVICE_ACCOUNT \
    --preferences="${preferences}" \
    "$@"
}

# sso_preferences <Zitadel's ID of the SSO provider>
sso_preferences() {
  jq -c --arg id "$1" '. + {SSO_PROVIDER_ID: $id}' <<<"${org_preferences}"
}

# onboard_sso <organisation> <oidc|saml>: its email domain is that of the matching fake server.
onboard_sso() {
  local idp_id
  idp_id="$(jq -er --arg type "$2" '.sso_idps[] | select(.type == $type) | .id' <<<"${identifiers}")" \
    || die "Zitadel has no $2 provider. Run make auth"
  onboard "$1" "$2.${base_domain}" "$(sso_preferences "${idp_id}")" --admin-hash="${user_id}"
}

main() {
  if [[ ! -f "${onboard_script}" ]]; then
    die "${onboard_script} not found. Set TEMPLATE to an encord-on-prem-template checkout"
  fi

  zitadel_login
  local tests_idp
  identifiers="$(secret_value zitadel-creds identifiers.json)"
  zitadel_org="$(jq -er .customer_org_id <<<"${identifiers}")"
  tests_idp="$(secret_value zitadel-integration-tests idp-id)"

  user_id="$(find_user)"
  if [[ -z "${user_id}" ]]; then
    step "Creating the user ${email}"
    user_id="$(create_user)"
  fi

  onboard Encord-Local "${email#*@}" "${org_preferences}" --admin-hash="${user_id}"
  onboard_sso Encord-OIDC oidc
  onboard_sso Encord-SAML saml
  # The name and domain that scripts/test-auth.sh expects.
  onboard "ACME SSO" sso.encord.ai "$(sso_preferences "${tests_idp}")"

  step "Log in at https://app.${base_domain} as ${email}, or with SSO as alice@oidc.${base_domain} or carol@saml.${base_domain}"
}

main
