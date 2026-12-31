#!/bin/bash

# Build the Encord images for arm64, so that they run natively on Apple silicon instead of
# emulated. They get the names of the published images and go straight into the kind node, so
# scripts/install.sh uses them without changes. ml-inference is left out, it is not running.
#
# With a second path, build the backend from that checkout as it is, uncommitted changes
# included, instead of from the release's commit. The frontend is then left alone.
#
# Usage: ENCORD_VERSION=2.74.0 scripts/build-images.sh path/to/cord-backend/<worktree> [checkout to build]

set -euo pipefail # no -x, it would trace the licence ID

source "$(dirname "$0")/lib.sh"

backend_repo="${1:?path to a cord-backend checkout}"
checkout="${2:-}"
images="images.app.encord.com/proxy/encord-app/europe-west2-docker.pkg.dev/cord-ai-platform"
base_image="europe-west2-docker.pkg.dev/cord-ai-platform/cord-api/ubuntu-esm:24.04"
local_base="encord-kind/ubuntu:24.04"

# What the two backend Dockerfiles copy, from the top of the repo and from projects/.
backend_files=(.dockerignore Cargo.toml Cargo.lock crates)
backend_projects=(
  api-server cloud-utils db encord_jcs labels message-broker ml-utils pubsub sqlacodegen
  web-auth zitadel-api-client
)

build() {
  docker build --platform linux/arm64 --provenance=false "$@"
}

build_base() {
  step "Building the base image"
  build --target runtime -t "${local_base}" - <"${repo_dir}/images/ubuntu.Dockerfile"
  build --target build -t "${local_base}-build" - <"${repo_dir}/images/ubuntu.Dockerfile"
}

# The source the release was built from, whatever the repo is on.
export_release_source() {
  local commit="$1"
  step "Exporting cord-backend ${commit}"
  if ! git -C "${backend_repo}" cat-file -e "${commit}^{commit}" 2>/dev/null; then
    git -C "${backend_repo}" fetch --no-tags origin "${commit}"
  fi

  git -C "${backend_repo}" archive "${commit}" "${backend_files[@]}" \
    | tar -x -C "${source_dir}"
  # Separately, because .gitattributes leaves projects/ out of an archive of the whole repo.
  git -C "${backend_repo}" archive "${commit}:projects" "${backend_projects[@]}" \
    | tar -x -C "${source_dir}/projects"
}

# The files of a checkout as they are now, without the ones git ignores.
export_checkout_source() {
  step "Copying ${checkout}"
  local file
  git -C "${checkout}" ls-files -z --cached --others --exclude-standard -- \
    "${backend_files[@]}" "${backend_projects[@]/#/projects/}" \
    | while IFS= read -r -d '' file; do
      # Deleted files are still listed until that is committed.
      if [[ -e "${checkout}/${file}" || -L "${checkout}/${file}" ]]; then
        printf '%s\0' "${file}"
      fi
    done \
    | tar -c -C "${checkout}" --null -T - \
    | tar -x -C "${source_dir}"
}

create_empty_env_files() {
  # The Dockerfiles copy the env files of Encord's own environments. On-prem reads
  # /secrets/.env.onprem instead, so empty ones will do.
  local env_file
  while read -r env_file; do
    : >"${source_dir}/${env_file}"
  done < <(sed -nE 's/^COPY \.\/(\.env\.[a-z_]+) .*/\1/p' "${source_dir}"/projects/*/deploy/Dockerfile)
}

build_backend() { # <project> <image>
  step "Building $1"
  build -t "$2" \
    -f "${source_dir}/projects/$1/deploy/Dockerfile" \
    --build-arg "IMAGE_TAG=${2##*:}" \
    --build-context "${base_image}=docker-image://${local_base}" \
    --build-context "${base_image}-build=docker-image://${local_base}-build" \
    "${source_dir}"
}

# Pulls the published image under another name, because the build takes over its own.
pull_published() { # <image> <local name>
  if docker image inspect "$2" >/dev/null 2>&1; then
    return
  fi

  # A login of our own, to keep the licence out of the user's docker config. That config also
  # says where the daemon is, so look that up first.
  local licence docker_host
  licence="$(licence_id)" || die "no licence in the cluster. Run REPLICATED_LICENSE_ID=... make up"
  docker_host="$(docker context inspect -f '{{.Endpoints.docker.Host}}')"
  mkdir -p "${tmp}/docker"
  echo '{}' >"${tmp}/docker/config.json"
  (
    export DOCKER_CONFIG="${tmp}/docker" DOCKER_HOST="${docker_host}"
    printf '%s' "${licence}" | docker login "${1%%/*}" -u "${licence}" --password-stdin
    docker pull --platform linux/amd64 "$1"
  )
  docker tag "$1" "$2"
}

build_frontend() { # <image>
  step "Building the frontend"
  local published_image="encord-kind/frontend-published:${1##*:}"
  pull_published "$1" "${published_image}"
  build -t "$1" --build-arg "PUBLISHED_IMAGE=${published_image}" \
    - <"${repo_dir}/images/frontend.Dockerfile"
}

load_into_node() { # <image...>
  step "Loading the images into the cluster"
  local image
  for image in "$@"; do
    docker save "${image}" | docker exec -i "${cluster}-control-plane" ctr -n k8s.io images import -
  done
}

main() {
  download_release
  local commit api_server message_broker frontend
  commit="$(release_tag api-server)"
  api_server="${images}/cord-api/cord-api:${commit}" # Celery and the migrations use it too
  message_broker="${images}/cord-message-broker/cord-message-broker:$(release_tag message-broker)"
  frontend="${images}/cord-frontend/cord-frontend:$(release_tag frontend)"

  tmp="$(mktemp -d)"
  trap 'rm -rf "${tmp}"' EXIT

  source_dir="${tmp}/cord-backend"
  mkdir -p "${source_dir}/projects"
  if [[ -n "${checkout}" ]]; then
    export_checkout_source
  else
    export_release_source "${commit}"
  fi
  create_empty_env_files

  build_base
  build_backend api-server "${api_server}"
  build_backend message-broker "${message_broker}"
  local built=("${api_server}" "${message_broker}")
  if [[ -z "${checkout}" ]]; then
    build_frontend "${frontend}"
    built+=("${frontend}")
  fi
  load_into_node "${built[@]}"

  if kubectl -n "${namespace}" get deployment encord-app-api-server >/dev/null 2>&1; then
    restart_app
  fi
}

main
