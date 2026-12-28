#!/usr/bin/env bash
# Bakes the golden qcow2 for one image definition (releases/<name>.env) and wraps it in
# the containerDisk image:
#   ./scripts/build-image.sh [name|version|codename]   e.g. 26.04, 26.04-580, noble
#   (or UBUNTU_RELEASE=26.04-580)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib/release.sh
. "${SCRIPT_DIR}/lib/release.sh"
load_release "${1:-${UBUNTU_RELEASE:-noble}}"

# The default release keeps the tag this script always built; the others are tagged
# like the published images: <version>, or <version>-<variant>.
default_tag="${IMAGE_TAG_BASE}"
if [ "${DEFAULT_RELEASE}" = "true" ]; then
  default_tag="latest"
fi
IMAGE_TAG="${IMAGE_TAG:-ghcr.io/igladun/ubuntu-nvidia-containerdisk:${default_tag}}"
PLATFORM="${PLATFORM:-linux/amd64}"
PUSH_IMAGE="${PUSH_IMAGE:-false}"
NO_CACHE="${NO_CACHE:-false}"
PULL_BASE="${PULL_BASE:-false}"
SKIP_BAKE="${SKIP_BAKE:-false}"

need() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Missing dependency: $1" >&2
    exit 1
  }
}

echo "[1/3] Checking Docker Buildx..."
need docker
docker buildx version >/dev/null

cd "${REPO_ROOT}"

if [ "${SKIP_BAKE}" != "true" ]; then
  echo "[2/3] Baking golden qcow2..."
  "${SCRIPT_DIR}/bake-image.sh" "${IMAGE_NAME}"
else
  echo "[2/3] Skipping qcow2 bake because SKIP_BAKE=true"
fi

test -f "out/ubuntu-${IMAGE_NAME}-golden.qcow2" || {
  echo "Missing baked disk: out/ubuntu-${IMAGE_NAME}-golden.qcow2" >&2
  exit 1
}

buildx_args=(
  --platform "${PLATFORM}"
  --build-arg "IMAGE_NAME=${IMAGE_NAME}"
  -t "${IMAGE_TAG}"
)

if [ "${NO_CACHE}" = "true" ]; then
  buildx_args+=(--no-cache)
fi

if [ "${PULL_BASE}" = "true" ]; then
  buildx_args+=(--pull)
fi

if [ "${PUSH_IMAGE}" = "true" ]; then
  echo "[3/3] Building and pushing image with Buildx..."
  docker buildx build \
    "${buildx_args[@]}" \
    --push \
    .
  echo "DONE: pushed ${IMAGE_TAG}"
else
  echo "[3/3] Building image locally with Buildx..."
  docker buildx build \
    "${buildx_args[@]}" \
    --load \
    .
  echo "DONE: built locally as ${IMAGE_TAG}"
fi
