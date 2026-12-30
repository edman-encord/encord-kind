#!/bin/bash

# Load the amd64-only Encord images into an arm64 kind node. The images are published as an
# index with only amd64 in it, and the node refuses to pull an index without its own
# architecture. Pulling the amd64 manifest by digest and tagging it works, and Docker Desktop
# emulates it.
#
# Usage: helm template ... | scripts/load-images.sh

set -euo pipefail # no -x, it would trace the licence ID

source "$(dirname "$0")/lib.sh"

node="${cluster}-control-plane"
registry="images.app.encord.com"

# containerd's own client, on the kind node.
node_ctr() {
  docker exec "${node}" ctr -n k8s.io "$@"
}

# The Encord images in the manifests on stdin. ml-inference is skipped: values/encord-app.yaml
# runs it at 0 replicas and it is big.
list_images() {
  grep -oE "${registry}/[^\"' ]+" | grep -v '/ml-inference:' | sort -u
}

is_loaded() { # <image>
  grep -qxF "$1" <<<"$(node_ctr images ls -q)"
}

# The digest of the amd64 image. Empty if the node can pull the image itself, because it has
# arm64 or is not an index.
amd64_digest() { # <repository> <tag>
  local index="application/vnd.oci.image.index.v1+json"
  local docker_list="application/vnd.docker.distribution.manifest.list.v2+json"
  local manifest="application/vnd.oci.image.manifest.v1+json"
  local docker_manifest="application/vnd.docker.distribution.manifest.v2+json"

  # The credentials go to curl on stdin, to stay out of the process list.
  local token
  token="$(printf 'user = "%s:%s"\n' "${licence}" "${licence}" \
    | curl -fsS -K - -G "https://${registry}/token" \
      --data-urlencode "service=${registry}" \
      --data-urlencode "scope=repository:$1:pull" \
    | jq -r '.token // .access_token')"

  printf 'header = "Authorization: Bearer %s"\n' "${token}" \
    | curl -fsSL -K - "https://${registry}/v2/$1/manifests/$2" \
      -H "Accept: ${index}, ${docker_list}, ${manifest}, ${docker_manifest}" \
    | jq -r '
        if any(.manifests[]?; .platform.architecture == "arm64") then empty
        else first(.manifests[]? | select(.platform.architecture == "amd64")).digest
        end'
}

load_image() { # <image>
  local image="$1"
  local path="${image#"${registry}"/}"
  local repository="${path%:*}"
  local tag="${path##*:}"

  if is_loaded "${image}"; then
    echo "Already loaded: ${image##*/}"
    return
  fi

  local digest
  digest="$(amd64_digest "${repository}" "${tag}")"
  if [[ -z "${digest}" ]]; then
    return
  fi

  echo "Loading amd64 image: ${image##*/}"
  local by_digest="${registry}/${repository}@${digest}"
  node_ctr images pull --user "${licence}:${licence}" --platform linux/amd64 "${by_digest}" >/dev/null
  node_ctr images tag --force "${by_digest}" "${image}" >/dev/null
}

main() {
  local images
  images="$(list_images)"

  if [[ "$(docker exec "${node}" uname -m)" != "aarch64" ]]; then
    return
  fi

  step "Loading images"
  licence="$(licence_id)"
  for image in ${images}; do
    load_image "${image}"
  done
}

main
