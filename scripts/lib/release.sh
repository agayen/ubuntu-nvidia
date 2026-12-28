#!/usr/bin/env bash
# Sourced by the build scripts: resolves which image to build, applies per-build
# overrides and renders the cloud-init seed files. Not meant to be executed.

RELEASES_DIR="${RELEASES_DIR:-${REPO_ROOT}/releases}"

# Keys every releases/<name>.env file must define.
RELEASE_KEYS=(
  UBUNTU_CODENAME
  UBUNTU_VERSION
  DEFAULT_RELEASE
  NVIDIA_REPO_DISTRO
  NVIDIA_REPO_KEY
  # nvidia-repo: NVIDIA's own apt repo (NVIDIA_REPO_DISTRO). ubuntu-archive: Ubuntu's
  # restricted component, which also carries driver branches NVIDIA's repo for that
  # release does not (580 on 26.04).
  NVIDIA_DRIVER_SOURCE
  NVIDIA_PACKAGING
  NVIDIA_DRIVER_VERSION
  CUDA_VERSION
)

# Keys a release file may leave out, as KEY=default.
OPTIONAL_KEYS=(
  # Set when an Ubuntu release has more than one image: the image is then tagged
  # <version>-<variant> (26.04-580) and selected by that name. Empty for the main image.
  IMAGE_VARIANT=
  # dev: runtime libraries plus compiler, headers and tools; runtime: libraries only;
  # none: no CUDA packages at all (driver only).
  CUDA_PROFILE=dev
  CONTAINER_TOOLKIT=true
)

# Keys a single build may override from the environment without editing the release
# file, e.g. CUDA_PROFILE=runtime ./scripts/build-image.sh 26.04
OVERRIDABLE_KEYS=(
  NVIDIA_DRIVER_SOURCE
  NVIDIA_DRIVER_VERSION
  CUDA_VERSION
  CUDA_PROFILE
  CONTAINER_TOOLKIT
)

# Captured once, when this file is sourced, so that the values load_release assigns
# are never mistaken for overrides. An empty value counts as "not overridden", which
# lets CI pass unset inputs straight through.
RELEASE_ENV_OVERRIDES=()
for _key in "${OVERRIDABLE_KEYS[@]}"; do
  if [ -n "${!_key:-}" ]; then
    RELEASE_ENV_OVERRIDES+=("${_key}=${!_key}")
  fi
done
unset _key

# Names of all image definitions (releases/<name>.env), one per line.
list_releases() {
  local file
  for file in "${RELEASES_DIR}"/*.env; do
    [ -f "${file}" ] || continue
    basename "${file}" .env
  done
}

# release_value <file> <key>: the value a release file assigns to a key (empty if none).
release_value() {
  sed -nE "s/^$2=(.*)\$/\1/p" "$1" | head -n 1
}

# Prints the image name for a selector: a file name ("resolute-580"), or a version or
# codename with the variant appended when the image has one ("26.04", "26.04-580",
# "resolute"). These are the image's tag and the names people actually type.
resolve_release() {
  local wanted="$1"
  local file
  local variant
  local suffix

  if [ -f "${RELEASES_DIR}/${wanted}.env" ]; then
    echo "${wanted}"
    return 0
  fi
  for file in "${RELEASES_DIR}"/*.env; do
    [ -f "${file}" ] || continue
    variant="$(release_value "${file}" IMAGE_VARIANT)"
    suffix="${variant:+-${variant}}"
    if [ "${wanted}" = "$(release_value "${file}" UBUNTU_VERSION)${suffix}" ] \
      || [ "${wanted}" = "$(release_value "${file}" UBUNTU_CODENAME)${suffix}" ]; then
      basename "${file}" .env
      return 0
    fi
  done

  echo "Unknown image '${wanted}'. Available: $(list_releases | tr '\n' ' ')" >&2
  return 1
}

# Sets the RELEASE_KEYS and OPTIONAL_KEYS variables for a selector (see resolve_release),
# with environment overrides applied, plus IMAGE_NAME (the file name without .env),
# IMAGE_TAG_BASE (<version> or <version>-<variant>), RELEASE_ENV_FILE and
# RELEASE_OVERRIDES (the names of the keys that were overridden, space separated).
load_release() {
  local entry
  local key
  local line

  IMAGE_NAME="$(resolve_release "$1")" || return 1
  RELEASE_ENV_FILE="${RELEASES_DIR}/${IMAGE_NAME}.env"

  # The settings end up in a file that root sources inside the bake VM, so refuse
  # anything that is not a comment, a blank line or a plain KEY=value assignment.
  while IFS= read -r line || [ -n "${line}" ]; do
    case "${line}" in
      '' | '#'*) continue ;;
    esac
    if [[ ! "${line}" =~ ^[A-Z][A-Z0-9_]*=[A-Za-z0-9._+~:-]*$ ]]; then
      echo "${RELEASE_ENV_FILE}: not a plain KEY=value line: ${line}" >&2
      return 1
    fi
  done < "${RELEASE_ENV_FILE}"

  for entry in "${OPTIONAL_KEYS[@]}"; do
    printf -v "${entry%%=*}" '%s' "${entry#*=}"
  done
  # shellcheck source=/dev/null
  . "${RELEASE_ENV_FILE}"

  RELEASE_OVERRIDES=""
  for entry in ${RELEASE_ENV_OVERRIDES[@]+"${RELEASE_ENV_OVERRIDES[@]}"}; do
    printf -v "${entry%%=*}" '%s' "${entry#*=}"
    RELEASE_OVERRIDES="${RELEASE_OVERRIDES:+${RELEASE_OVERRIDES} }${entry%%=*}"
  done

  for key in "${RELEASE_KEYS[@]}" "${OPTIONAL_KEYS[@]%%=*}"; do
    # IMAGE_VARIANT is the one setting that may be empty.
    if [ "${key}" = "IMAGE_VARIANT" ] && [ -z "${IMAGE_VARIANT}" ]; then
      continue
    fi
    if [[ ! "${!key:-}" =~ ^[A-Za-z0-9._+~:-]+$ ]]; then
      echo "${key} is missing or not a plain value: '${!key:-}' (${RELEASE_ENV_FILE})" >&2
      return 1
    fi
  done
  if [[ -n "${IMAGE_VARIANT}" && ! "${IMAGE_VARIANT}" =~ ^[a-z0-9][a-z0-9.-]*$ ]]; then
    echo "IMAGE_VARIANT must be lower-case letters, digits, dots and dashes, not '${IMAGE_VARIANT}'" >&2
    return 1
  fi
  case "${NVIDIA_PACKAGING}" in
    branch-suffixed | unified) ;;
    *)
      echo "NVIDIA_PACKAGING must be branch-suffixed or unified, not '${NVIDIA_PACKAGING}'" >&2
      return 1
      ;;
  esac
  case "${NVIDIA_DRIVER_SOURCE}" in
    nvidia-repo)
      # NVIDIA's repo keeps every build it ever published, so the image is pinned to one.
      if [[ ! "${NVIDIA_DRIVER_VERSION}" =~ ^[0-9]+\.[0-9] ]]; then
        echo "NVIDIA_DRIVER_VERSION must be a full apt version such as 620.70.10-1ubuntu1 with NVIDIA_DRIVER_SOURCE=nvidia-repo, not '${NVIDIA_DRIVER_VERSION}'" >&2
        return 1
      fi
      ;;
    ubuntu-archive)
      # Release files pin a full version here too; a bare branch ("580": the newest build
      # at bake time) is accepted for one-off builds.
      if [[ ! "${NVIDIA_DRIVER_VERSION}" =~ ^[0-9]+(\.[0-9].*)?$ ]]; then
        echo "NVIDIA_DRIVER_VERSION must be a driver branch such as 580 or a full apt version with NVIDIA_DRIVER_SOURCE=ubuntu-archive, not '${NVIDIA_DRIVER_VERSION}'" >&2
        return 1
      fi
      ;;
    *)
      echo "NVIDIA_DRIVER_SOURCE must be nvidia-repo or ubuntu-archive, not '${NVIDIA_DRIVER_SOURCE}'" >&2
      return 1
      ;;
  esac
  case "${CUDA_PROFILE}" in
    dev | runtime | none) ;;
    *)
      echo "CUDA_PROFILE must be dev, runtime or none, not '${CUDA_PROFILE}'" >&2
      return 1
      ;;
  esac
  case "${CONTAINER_TOOLKIT}" in
    true | false) ;;
    *)
      echo "CONTAINER_TOOLKIT must be true or false, not '${CONTAINER_TOOLKIT}'" >&2
      return 1
      ;;
  esac
  if [[ ! "${CUDA_VERSION}" =~ ^[0-9]+\.[0-9]+$ ]]; then
    echo "CUDA_VERSION must look like 13.5, not '${CUDA_VERSION}'" >&2
    return 1
  fi

  # Read by the scripts that source this file (build-image.sh, the lint workflow).
  # shellcheck disable=SC2034
  IMAGE_TAG_BASE="${UBUNTU_VERSION}${IMAGE_VARIANT:+-${IMAGE_VARIANT}}"
}

# One line describing what the loaded image definition will bake.
describe_release() {
  local driver="NVIDIA driver ${NVIDIA_DRIVER_VERSION}"
  local cuda="CUDA ${CUDA_VERSION} (${CUDA_PROFILE})"
  local toolkit="with"

  [ "${NVIDIA_DRIVER_SOURCE}" != "ubuntu-archive" ] || driver+=" from the Ubuntu archive"
  [ "${CUDA_PROFILE}" != "none" ] || cuda="no CUDA"
  [ "${CONTAINER_TOOLKIT}" = "true" ] || toolkit="without"
  echo "${IMAGE_NAME}: Ubuntu ${UBUNTU_VERSION} (${UBUNTU_CODENAME}), ${driver}, ${cuda}, ${toolkit} the container toolkit${RELEASE_OVERRIDES:+ [overridden from the environment: ${RELEASE_OVERRIDES}]}"
}

# render_cloud_init <cloud-init dir> <output dir>
# Writes user-data and meta-data for the loaded image: @@UBUNTU_CODENAME@@ becomes the
# codename, and the line holding @@RELEASE_ENV@@ becomes the effective settings as
# KEY=value lines at that line's indentation (it sits inside a write_files block scalar).
render_cloud_init() {
  local src="$1"
  local dst="$2"
  local file
  local key
  local settings=""

  for key in "${RELEASE_KEYS[@]}" "${OPTIONAL_KEYS[@]%%=*}"; do
    settings+="${key}=${!key}"$'\n'
  done

  mkdir -p "${dst}"
  for file in user-data meta-data; do
    [ -f "${src}/${file}" ] || {
      echo "Missing cloud-init ${file}: ${src}/${file}" >&2
      return 1
    }
    RELEASE_SETTINGS="${settings}" awk -v codename="${UBUNTU_CODENAME}" '
      /@@RELEASE_ENV@@/ {
        indent = $0
        sub(/@@RELEASE_ENV@@.*/, "", indent)
        count = split(ENVIRON["RELEASE_SETTINGS"], lines, "\n")
        for (i = 1; i <= count; i++) {
          if (lines[i] != "") {
            print indent lines[i]
          }
        }
        next
      }
      {
        gsub(/@@UBUNTU_CODENAME@@/, codename)
        print
      }
    ' "${src}/${file}" > "${dst}/${file}"
    if grep -q '@@' "${dst}/${file}"; then
      echo "Unrendered placeholder left in ${dst}/${file}" >&2
      return 1
    fi
  done
}
