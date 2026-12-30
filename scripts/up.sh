#!/bin/bash

# Create the kind cluster and everything a customer would provide before installing
# Encord: Gateway API, Envoy Gateway, Postgres, ClickHouse, Redis and a TLS cert.

set -euxo pipefail

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
cluster="encord"
namespace="encord-app"
base_domain="encord.localtest.me"
# Envoy Gateway and Gateway API versions. Gateway API matches what Entrust runs.
envoy_gateway_version="v1.8.4"
gateway_api_version="v1.5.0"

if ! kind get clusters | grep -qx "${cluster}"; then
  kind create cluster --config "${repo_dir}/kind.yaml"
fi
kubectl config use-context "kind-${cluster}"

kubectl apply --server-side -f \
  "https://github.com/kubernetes-sigs/gateway-api/releases/download/${gateway_api_version}/experimental-install.yaml"

# Envoy Gateway's own CRDs. --skip-crds below skips these too, not only the Gateway API ones.
helm template eg-crds oci://docker.io/envoyproxy/gateway-crds-helm \
  --version "${envoy_gateway_version}" \
  --set crds.gatewayAPI.enabled=false --set crds.envoyGateway.enabled=true \
  | kubectl apply --server-side -f -

helm upgrade --install eg oci://docker.io/envoyproxy/gateway-helm \
  --version "${envoy_gateway_version}" \
  -n envoy-gateway-system --create-namespace \
  --skip-crds --wait

kubectl create namespace "${namespace}" --dry-run=client -o yaml | kubectl apply -f -
kubectl apply -n "${namespace}" -f "${repo_dir}/manifests/infra/"

# Wildcard self-signed cert for every Encord hostname, kept out of git in .state/.
state_dir="${repo_dir}/.state"
mkdir -p "${state_dir}"
if [[ ! -f "${state_dir}/wildcard.crt" ]]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
    -subj "/CN=*.${base_domain}" \
    -addext "subjectAltName=DNS:*.${base_domain},DNS:${base_domain}" \
    -keyout "${state_dir}/wildcard.key" -out "${state_dir}/wildcard.crt"
fi
kubectl create secret tls encord-wildcard-tls -n "${namespace}" \
  --cert "${state_dir}/wildcard.crt" --key "${state_dir}/wildcard.key" \
  --dry-run=client -o yaml | kubectl apply -f -

# Public CAs plus our own cert, mounted into the app pods by values/local-services.yaml.
# Server-side, because the bundle is too big for the last-applied annotation.
cat /etc/ssl/cert.pem "${state_dir}/wildcard.crt" >"${state_dir}/ca-bundle.crt"
kubectl create configmap encord-kind-ca -n "${namespace}" \
  --from-file=ca-bundle.crt="${state_dir}/ca-bundle.crt" \
  --from-file=ca.crt="${state_dir}/wildcard.crt" \
  --dry-run=client -o yaml | kubectl apply --server-side -f -

kubectl apply -f "${repo_dir}/manifests/gateway/"

# The app charts pull through Replicated's image proxy with the pull secret
# encord-app-registry, which the proxy accepts with the licence ID as both username
# and password. values/common.yaml sets global.imagePullSecretExists so the
# dependencies chart doesn't try to create it from Replicated-injected values.
if [[ -n ${REPLICATED_LICENSE_ID:-} ]]; then
  set +x # keep the licence ID out of the trace
  kubectl create secret docker-registry encord-app-registry -n "${namespace}" \
    --docker-server=images.app.encord.com \
    --docker-username="${REPLICATED_LICENSE_ID}" \
    --docker-password="${REPLICATED_LICENSE_ID}" \
    --dry-run=client -o yaml | kubectl apply -f -
  set -x
else
  echo 'Warning: REPLICATED_LICENSE_ID not set, so encord-app-registry was not created and app images will not pull' >&2
fi

# Inside the cluster *.localtest.me resolves to the pod itself. Rewrite every
# Encord hostname to the Envoy service, so pods reach auth.<base_domain> the same
# way a browser does. Envoy Gateway names that service itself, so look it up by label.
envoy_service=""
for _ in $(seq 60); do
  envoy_service="$(kubectl get service -n envoy-gateway-system \
    -l "gateway.envoyproxy.io/owning-gateway-name=encord,gateway.envoyproxy.io/owning-gateway-namespace=${namespace}" \
    -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || true)"
  [[ -n ${envoy_service} ]] && break
  sleep 2
done
if [[ -z ${envoy_service} ]]; then
  echo 'Error: Envoy Gateway created no service for Gateway encord' >&2
  exit 1
fi

corefile="$(mktemp "${TMPDIR:-/tmp}/Corefile.XXXXXX")"
trap 'rm -f "${corefile}"' EXIT
domain_regex="$(printf '%s' "${base_domain}" | sed 's/\./\\./g')"
# Passed through the environment, not awk -v, which would eat the backslashes.
export COREDNS_RULE="    rewrite stop name regex (.+)\.${domain_regex}\.? ${envoy_service}.envoy-gateway-system.svc.cluster.local answer auto # encord-kind"
kubectl get configmap coredns -n kube-system -o jsonpath='{.data.Corefile}' \
  | grep -v 'encord-kind' \
  | awk '/^ *kubernetes cluster.local/ { print ENVIRON["COREDNS_RULE"] } { print }' >"${corefile}"
if ! grep -q 'encord-kind' "${corefile}"; then
  echo 'Error: no "kubernetes cluster.local" line in the CoreDNS Corefile to add the rewrite before' >&2
  exit 1
fi
kubectl create configmap coredns -n kube-system --from-file=Corefile="${corefile}" \
  --dry-run=client -o yaml | kubectl apply -f -
kubectl rollout restart deployment/coredns -n kube-system
kubectl rollout status deployment/coredns -n kube-system --timeout=2m

kubectl rollout status -n "${namespace}" statefulset/postgres statefulset/clickhouse \
  deployment/redis deployment/fake-gcs deployment/fake-oauth --timeout=5m
