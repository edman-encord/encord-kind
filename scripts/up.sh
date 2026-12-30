#!/bin/bash

# Create the kind cluster and everything a customer would provide before installing
# Encord: Gateway API, Envoy Gateway, Postgres, ClickHouse, Redis and a TLS cert.
# Safe to run again.
#
# Usage: REPLICATED_LICENSE_ID=... scripts/up.sh

set -euo pipefail # no -x, it would trace the licence ID

source "$(dirname "$0")/lib.sh"

gateway_api_version="v1.5.0" # what Entrust runs
envoy_gateway_version="v1.8.4"

create_cluster() {
  step "Creating the cluster"
  if ! grep -qx "${cluster}" <<<"$(kind get clusters)"; then
    kind create cluster --config "${repo_dir}/kind.yaml"
  fi
  kubectl config use-context "${context}"
  kubectl create namespace "${namespace}" --dry-run=client -o yaml | kubectl apply -f -
}

install_envoy_gateway() {
  step "Installing Envoy Gateway"
  kubectl apply --server-side -f \
    "https://github.com/kubernetes-sigs/gateway-api/releases/download/${gateway_api_version}/experimental-install.yaml"

  # Envoy Gateway's own CRDs. --skip-crds below skips these too, not only the Gateway API ones.
  helm template eg-crds oci://docker.io/envoyproxy/gateway-crds-helm \
    --version "${envoy_gateway_version}" \
    --set crds.gatewayAPI.enabled=false \
    --set crds.envoyGateway.enabled=true \
    | kubectl apply --server-side -f -

  helm upgrade --install eg oci://docker.io/envoyproxy/gateway-helm \
    --kube-context "${context}" \
    --version "${envoy_gateway_version}" \
    -n envoy-gateway-system --create-namespace \
    --skip-crds --wait
}

# A self-signed wildcard cert for every Encord hostname.
create_certificate() {
  step "Creating the TLS certificate"
  mkdir -p "${state_dir}"
  if [[ ! -f "${wildcard_cert}" ]]; then
    openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
      -subj "/CN=*.${base_domain}" \
      -addext "subjectAltName=DNS:*.${base_domain},DNS:${base_domain}" \
      -keyout "${wildcard_key}" -out "${wildcard_cert}"
  fi

  kubectl -n "${namespace}" create secret tls encord-wildcard-tls \
    --cert "${wildcard_cert}" --key "${wildcard_key}" \
    --dry-run=client -o yaml | kubectl apply -f -

  # Public CAs plus our own cert, mounted into the app pods by values/encord-app.yaml.
  # Server-side, because the bundle is too big for the last-applied annotation.
  cat /etc/ssl/cert.pem "${wildcard_cert}" >"${state_dir}/ca-bundle.crt"
  kubectl -n "${namespace}" create configmap encord-kind-ca \
    --from-file=ca-bundle.crt="${state_dir}/ca-bundle.crt" \
    --from-file=ca.crt="${wildcard_cert}" \
    --dry-run=client -o yaml | kubectl apply --server-side -f -
}

# Postgres, ClickHouse, Redis, fake GCS and the shared Gateway.
install_backfills() {
  step "Installing encord-backfills"
  helm upgrade --install encord-backfills "${repo_dir}/charts/encord-backfills" \
    --kube-context "${context}" -n "${namespace}" \
    -f "${common_values}" \
    --wait --timeout 5m
}

# The app images come through Replicated's proxy, which takes the licence ID as both
# username and password.
create_pull_secret() {
  if [[ -z "${REPLICATED_LICENSE_ID:-}" ]]; then
    echo "Warning: REPLICATED_LICENSE_ID is not set, so the pull secret was left as it is." >&2
    echo "Without one, make install cannot download Encord." >&2
    return
  fi

  step "Creating the image pull secret"
  kubectl -n "${namespace}" create secret docker-registry encord-app-registry \
    --docker-server=images.app.encord.com \
    --docker-username="${REPLICATED_LICENSE_ID}" \
    --docker-password="${REPLICATED_LICENSE_ID}" \
    --dry-run=client -o yaml | kubectl apply -f -
}

# Envoy Gateway picks the name of its service itself, so look it up by label.
find_envoy_service() {
  local labels="gateway.envoyproxy.io/owning-gateway-name=encord"
  labels+=",gateway.envoyproxy.io/owning-gateway-namespace=${namespace}"

  local service
  for _ in {1..60}; do
    service="$(kubectl get service -n envoy-gateway-system -l "${labels}" \
      -o jsonpath='{.items[*].metadata.name}')"
    if [[ -n "${service}" ]]; then
      echo "${service}"
      return
    fi
    sleep 2
  done
  die "Envoy Gateway created no service for the Gateway encord"
}

# Inside the cluster *.localtest.me resolves to 127.0.0.1, the pod itself. Point every Encord
# hostname at Envoy instead, so pods reach auth.<base_domain> the same way a browser does.
configure_cluster_dns() {
  step "Pointing *.${base_domain} at the gateway inside the cluster"
  local envoy_service corefile
  envoy_service="$(find_envoy_service)"

  # Our line ends in "# encord-kind", so that a rerun replaces it. It goes to awk through the
  # environment because awk -v would eat the backslashes.
  local rule="    rewrite stop name regex (.+)\.${base_domain//./\\.}\.?"
  rule+=" ${envoy_service}.envoy-gateway-system.svc.cluster.local answer auto # encord-kind"
  corefile="$(kubectl get configmap coredns -n kube-system -o jsonpath='{.data.Corefile}' \
    | grep -v '# encord-kind' \
    | rule="${rule}" awk '/^ *kubernetes cluster.local/ { print ENVIRON["rule"] } { print }')"
  if [[ "${corefile}" != *"# encord-kind"* ]]; then
    die "found no \"kubernetes cluster.local\" line in the CoreDNS config to add our rule before"
  fi

  kubectl create configmap coredns -n kube-system --from-literal=Corefile="${corefile}" \
    --dry-run=client -o yaml | kubectl apply -f -
  kubectl rollout restart deployment/coredns -n kube-system
  kubectl rollout status deployment/coredns -n kube-system --timeout=2m
}

main() {
  create_cluster
  install_envoy_gateway
  create_certificate
  install_backfills
  create_pull_secret
  configure_cluster_dns
}

main
