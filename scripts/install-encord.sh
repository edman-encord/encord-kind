#!/bin/bash

# Install the on-prem charts from a cord-backend checkout, so the branch you are
# working on is what gets tested.
#
# Usage: scripts/install-encord.sh [path/to/cord-backend/<worktree>/replicated]

set -euxo pipefail

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
charts_dir="${1:-${HOME}/git/encord-team/cord-backend/master/replicated}"
namespace="encord-app"
values="${repo_dir}/values/common.yaml"
dependencies_values="${repo_dir}/values/dependencies.yaml"
state_dir="${repo_dir}/.state"

"${repo_dir}/scripts/generate-values.sh"
generated_values="${state_dir}/generated.yaml"

for f in "${values}" "${dependencies_values}"; do
  if [[ ! -f "${f}" ]]; then
    echo "Error: ${f} not found. Copy the matching values/*.example.yaml and fill it in." >&2
    exit 1
  fi
done

# encord-app-dependencies pulls Zitadel from this repo by URL, which helm only
# resolves when the repo is registered.
helm repo add zitadel https://charts.zitadel.com --force-update

for chart in encord-app-dependencies encord-app; do
  helm dependency build "${charts_dir}/${chart}"
done

# Order matters: the dependencies chart provides Zitadel, RabbitMQ and Redis.
# Zitadel serves HTTPS itself, with the wildcard cert scripts/up.sh made.
# The chart takes both base64-encoded. Schema validation is off because the Zitadel chart's
# schema has an external $ref, which Helm 4 refuses to load.
for ext in crt key; do
  (umask 077 && base64 <"${state_dir}/wildcard.${ext}" | tr -d '\n' >"${state_dir}/wildcard.${ext}.b64")
done
helm upgrade --install encord-app-dependencies "${charts_dir}/encord-app-dependencies" \
  --skip-schema-validation \
  -n "${namespace}" -f "${values}" -f "${generated_values}" -f "${dependencies_values}" \
  --set-file "encord-platform-auth.zitadel.configmapConfig.TLS.Cert=${state_dir}/wildcard.crt.b64" \
  --set-file "encord-platform-auth.zitadel.configmapConfig.TLS.Key=${state_dir}/wildcard.key.b64" \
  --wait --timeout 15m

helm upgrade --install encord-app "${charts_dir}/encord-app" \
  -n "${namespace}" -f "${values}" -f "${generated_values}" \
  -f "${repo_dir}/values/resources.yaml" -f "${repo_dir}/values/local-services.yaml" \
  --wait --timeout 15m
