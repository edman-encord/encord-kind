#!/bin/bash

# Install the on-prem charts: the published release by default, as a customer does, or the
# charts of a cord-backend checkout, to test a branch.
#
# Usage: ENCORD_VERSION=2.74.0 scripts/install.sh [--app-only] [path/to/cord-backend/<worktree>/replicated]
#
# --app-only leaves encord-app-dependencies as it is.

set -euo pipefail # no -x, it would trace the licence ID

source "$(dirname "$0")/lib.sh"

app_only=false
if [[ "${1:-}" == "--app-only" ]]; then
  app_only=true
  shift
fi
charts_dir="${1:-${release_dir}}"
image_tags=() # extra helm arguments, only for a branch's charts

prepare_branch_charts() {
  step "Building the charts in ${charts_dir}"
  # encord-app-dependencies pulls Zitadel from this repo by URL, which helm only resolves
  # when the repo is registered.
  helm repo add zitadel https://charts.zitadel.com --force-update
  helm dependency build "${charts_dir}/encord-app-dependencies"
  helm dependency build "${charts_dir}/encord-app"

  # The image tags in the source charts are old placeholders, the release build sets the real
  # ones. So a branch's charts run with the images of the release.
  local chart_yaml subchart tag
  for chart_yaml in "${release_dir}"/encord-app/charts/*/Chart.yaml; do
    subchart="$(basename "$(dirname "${chart_yaml}")")"
    tag="$(release_tag "${subchart}")"
    if [[ -n "${tag}" ]]; then
      image_tags+=(--set-string "${subchart}.image.tag=${tag}")
    fi
  done
}

# base64_file <file>: write it base64-encoded next to the original, and print the new path.
base64_file() {
  (umask 077 && base64 <"$1" | tr -d '\n' >"$1.b64")
  echo "$1.b64"
}

# Zitadel, RabbitMQ and Redis.
install_dependencies() {
  step "Installing encord-app-dependencies"
  # Zitadel serves HTTPS itself, with our wildcard cert, which its chart takes in base64.
  local tls="encord-platform-auth.zitadel.configmapConfig.TLS"
  local cert key
  cert="$(base64_file "${wildcard_cert}")"
  key="$(base64_file "${wildcard_key}")"

  # Schema validation is off because the Zitadel chart's schema has an external $ref, which
  # Helm 4 refuses to load.
  helm upgrade --install encord-app-dependencies "${charts_dir}/encord-app-dependencies" \
    --kube-context "${context}" -n "${namespace}" \
    -f "${common_values}" \
    -f "${generated_values}" \
    -f "${repo_dir}/values/encord-app-dependencies.yaml" \
    --set-file "${tls}.Cert=${cert}" \
    --set-file "${tls}.Key=${key}" \
    --skip-schema-validation \
    --wait --timeout 15m
}

install_app() {
  local args=(
    "${charts_dir}/encord-app"
    --kube-context "${context}" -n "${namespace}"
    -f "${common_values}"
    -f "${generated_values}"
    -f "${repo_dir}/values/encord-app.yaml"
    ${image_tags[@]+"${image_tags[@]}"} # macOS's bash 3 fails on an empty array otherwise
  )
  helm template encord-app "${args[@]}" | "${repo_dir}/scripts/load-images.sh"

  step "Installing encord-app"
  helm upgrade --install encord-app "${args[@]}" --wait --timeout 15m
}

main() {
  "${repo_dir}/scripts/generate-values.sh"
  download_release
  if [[ "${charts_dir}" != "${release_dir}" ]]; then
    prepare_branch_charts
  fi
  if [[ "${app_only}" == false ]]; then
    install_dependencies
  fi
  install_app
}

main
