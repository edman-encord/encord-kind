#!/bin/bash

# Run cord-backend's zitadel-integration-tests against the cluster, at the release's commit.
# They log in with a password and with SSO. Needs make auth and make seed first.
#
# Usage: ENCORD_VERSION=2.74.0 scripts/test-auth.sh path/to/cord-backend/<worktree> [pytest arguments]

set -euo pipefail # no -x, it would trace credentials

source "$(dirname "$0")/lib.sh"

backend_dir="${1:?path to a cord-backend checkout}"
shift
# The tests' own identity provider, see zitadel/integration-tests-idp.tf.
idp_port=56789
uv_image="ghcr.io/astral-sh/uv:0.13.6-python3.12-trixie-slim" # uv as in the tests' Dockerfile

prepare_tests() {
  local commit
  commit="$(release_tag api-server)"
  [[ -n "${commit}" ]] || die "release ${ENCORD_VERSION} names no commit for api-server"

  tmp="$(mktemp -d)"
  trap 'rm -rf "${tmp}"' EXIT
  mkdir -p "${tmp}/src" "${tmp}/credentials"
  # One path at a time: the repo's .gitattributes leaves projects/ out of a normal archive.
  local project
  for project in zitadel-integration-tests zitadel-api-client; do
    mkdir -p "${tmp}/src/${project}"
    git -C "${backend_dir}" archive "${commit}:projects/${project}" | tar -x -C "${tmp}/src/${project}"
  done

  local file
  for file in auth-api-app identifiers service-account; do
    secret_value zitadel-creds "${file}.json" >"${tmp}/credentials/${file}.json"
  done
}

# In a container, to need no Python here. The tests' identity provider only listens on
# localhost, which a published port cannot reach, hence the change to its default host.
run_tests() {
  step "Running zitadel-integration-tests"
  docker run --rm \
    --add-host "api.${base_domain}:host-gateway" \
    --add-host "auth.${base_domain}:host-gateway" \
    -p "127.0.0.1:${idp_port}:${idp_port}" \
    -v "${tmp}/src:/projects" -w /projects/zitadel-integration-tests \
    -v "${tmp}/credentials:/credentials:ro" \
    -v "${state_dir}/ca-bundle.crt:/ca-bundle.crt:ro" \
    -v encord-kind-uv-cache:/root/.cache/uv \
    -e SSL_CERT_FILE=/ca-bundle.crt -e REQUESTS_CA_BUNDLE=/ca-bundle.crt \
    -e ENCORD_API_URL="https://api.${base_domain}" \
    -e ENCORD_PLATFORM_URL="https://app.${base_domain}" \
    -e ZITADEL_SECRETS_DIR=/credentials \
    -e PYTHONPATH=src -e UV_LINK_MODE=copy \
    "${uv_image}" uv run --frozen python -c '
import functools, sys, pytest
from pytest_httpserver import HTTPServer
HTTPServer.__init__ = functools.partialmethod(HTTPServer.__init__, host="0.0.0.0")
sys.exit(pytest.main(sys.argv[1:]))' "$@"
}

main() {
  umask 077
  prepare_tests
  run_tests "$@"
}

main "$@"
