# Settings and helpers shared by the other scripts, which source this file.
# shellcheck shell=bash disable=SC2034

cluster="encord"
context="kind-${cluster}"
namespace="encord-app"
base_domain="encord.localtest.me" # must match global.baseDomain in values/common.yaml

repo_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
state_dir="${repo_dir}/.state" # generated files and credentials, not in git
common_values="${repo_dir}/values/common.yaml"
generated_values="${state_dir}/generated.yaml"
release_dir="${state_dir}/charts/${ENCORD_VERSION:-}" # the published charts, see download_release
wildcard_cert="${state_dir}/wildcard.crt"
wildcard_key="${state_dir}/wildcard.key"

step() {
  echo "==> $*"
}

die() {
  echo "Error: $*" >&2
  exit 1
}

# Always use our cluster, whatever the current context is.
kubectl() {
  command kubectl --context "${context}" "$@"
}

# secret_value <secret> <key>
secret_value() {
  kubectl -n "${namespace}" get secret "$1" -o json | jq -er --arg key "$2" '.data[$key] | @base64d'
}

# The Replicated licence ID, which scripts/up.sh stores in the image pull secret.
licence_id() {
  secret_value encord-app-registry .dockerconfigjson \
    | jq -er '.auths["images.app.encord.com"].password'
}

# Replicated writes the licence into the published charts, so they stay in .state/.
download_release() (
  : "${ENCORD_VERSION:?set it to an on-prem release, e.g. 2.74.0}"
  if [[ -d "${release_dir}/encord-app" && -d "${release_dir}/encord-app-dependencies" ]]; then
    exit 0
  fi

  step "Downloading Encord ${ENCORD_VERSION}"
  local licence
  licence="$(licence_id)" || die "no licence in the cluster. Run REPLICATED_LICENSE_ID=... make up"

  # A login of our own, to leave the user's helm config alone.
  local login_dir registry_config
  login_dir="$(mktemp -d)"
  trap 'rm -rf "${login_dir}"' EXIT # on leaving the function, which runs in a subshell
  registry_config="${login_dir}/registry.json"
  printf '%s' "${licence}" | helm registry login registry.encord.com \
    --registry-config "${registry_config}" -u "${licence}" --password-stdin

  (umask 077 && mkdir -p "${release_dir}")
  local chart
  for chart in encord-app-dependencies encord-app; do
    helm pull "oci://registry.encord.com/encord-app/stable/${chart}" \
      --version "${ENCORD_VERSION}" --registry-config "${registry_config}" \
      --untar -d "${release_dir}"
  done
)

# release_tag <subchart>: the image tag the release uses for it, which is the commit it was
# built from. Empty if it has none.
release_tag() {
  sed -nE 's/^appVersion: "?([0-9a-f]{40})"?$/\1/p' "${release_dir}/encord-app/charts/$1/Chart.yaml"
}

# restart <deployment...>
restart() {
  kubectl -n "${namespace}" rollout restart "$@"
  local deployment
  for deployment in "$@"; do
    kubectl -n "${namespace}" rollout status "${deployment}" --timeout 5m
  done
}

# Makes the pods pick up new secrets or images. The api-server goes first, alone: it needs the
# most memory, and a restart briefly runs two of it.
restart_app() {
  step "Restarting the app"
  restart deployment/encord-app-api-server
  restart deployment/encord-app-{celery-worker,celery-beat,message-broker,frontend}
}
