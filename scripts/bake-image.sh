#!/usr/bin/env bash
# Bakes the golden qcow2 for one image definition (releases/<name>.env):
#   ./scripts/bake-image.sh [name|version|codename]   e.g. 26.04, 26.04-580, noble
#   (or UBUNTU_RELEASE=26.04-580)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
WORKDIR="${WORKDIR:-${REPO_ROOT}/out}"

# shellcheck source-path=SCRIPTDIR
# shellcheck source=lib/release.sh
. "${SCRIPT_DIR}/lib/release.sh"
load_release "${1:-${UBUNTU_RELEASE:-noble}}"

BASE_IMG_URL="${BASE_IMG_URL:-https://cloud-images.ubuntu.com/${UBUNTU_CODENAME}/current/${UBUNTU_CODENAME}-server-cloudimg-amd64.img}"
# The upstream cloud image is shared by every image of the same Ubuntu release; the
# rest is per image, so several can bake side by side in one WORKDIR.
BASE_IMG="${WORKDIR}/ubuntu-${UBUNTU_CODENAME}-base.qcow2"
GOLD_IMG="${WORKDIR}/ubuntu-${IMAGE_NAME}-golden.qcow2"
SEED_DIR="${WORKDIR}/seed-${IMAGE_NAME}"
SEED_ISO="${WORKDIR}/seed-${IMAGE_NAME}.iso"
UEFI_VARS="${WORKDIR}/OVMF_VARS-${IMAGE_NAME}.fd"
BAKE_LOG="${WORKDIR}/bake-${IMAGE_NAME}.log"

DISK_SIZE="${DISK_SIZE:-100G}"
QEMU_MEM="${QEMU_MEM:-8192}"
# Every host CPU by default: the DKMS module build inside the VM runs one compile job
# per vCPU.
QEMU_SMP="${QEMU_SMP:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}"

CLOUD_INIT_DIR="${CLOUD_INIT_DIR:-${REPO_ROOT}/cloud-init}"

need() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "Missing dependency: $1" >&2
    exit 1
  }
}

find_qemu_firmware() {
  local dir
  local code
  local vars

  for dir in \
    /usr/share/OVMF \
    /usr/share/ovmf \
    /usr/share/qemu \
    /opt/homebrew/Cellar/qemu/*/share/qemu \
    /opt/homebrew/share/qemu \
    /usr/local/Cellar/qemu/*/share/qemu \
    /usr/local/share/qemu
  do
    for code in OVMF_CODE_4M.fd OVMF_CODE.fd ovmf_code_x64.bin edk2-x86_64-code.fd; do
      for vars in OVMF_VARS_4M.fd OVMF_VARS.fd ovmf_vars_x64.bin edk2-i386-vars.fd; do
        if [ -f "${dir}/${code}" ] && [ -f "${dir}/${vars}" ]; then
          QEMU_UEFI_CODE="${dir}/${code}"
          QEMU_UEFI_VARS_TEMPLATE="${dir}/${vars}"
          return 0
        fi
      done
    done
  done

  return 1
}

describe_release
echo "[1/6] Checking local dependencies..."
need curl
need qemu-img
need mkisofs
need qemu-system-x86_64
find_qemu_firmware || {
  echo "Missing OVMF/QEMU firmware files." >&2
  exit 1
}

# Use hardware KVM acceleration when the runner exposes a writable /dev/kvm
# (Blacksmith runners do); fall back to slow-but-correct TCG emulation otherwise.
QEMU_ACCEL="tcg"
qemu_cpu_args=()
if [ -w /dev/kvm ]; then
  QEMU_ACCEL="kvm"
  # Expose the host CPU (AVX and friends) instead of QEMU's lowest-common-denominator
  # default model: the DKMS module build and the apt unpacking are CPU-bound.
  qemu_cpu_args=(-cpu host)
fi
echo "QEMU acceleration: ${QEMU_ACCEL}, ${QEMU_SMP} vCPUs, ${QEMU_MEM} MiB"

# A bake that stalls without failing (a hung download, a stuck apt lock) would otherwise
# sit there until someone notices or the CI job times out. With KVM a bake takes minutes,
# so 90 minutes is far beyond a healthy one; software emulation has no sensible bound,
# so there is no limit unless BAKE_TIMEOUT is set (a duration for timeout(1); 0 = none).
if [ "${QEMU_ACCEL}" = "kvm" ]; then
  BAKE_TIMEOUT="${BAKE_TIMEOUT:-90m}"
else
  BAKE_TIMEOUT="${BAKE_TIMEOUT:-0}"
fi
qemu_timeout=()
if [ "${BAKE_TIMEOUT}" != "0" ] && command -v timeout >/dev/null 2>&1; then
  # --foreground keeps QEMU attached to the terminal when the script is run by hand.
  qemu_timeout=(timeout --foreground "${BAKE_TIMEOUT}")
fi

mkdir -p "${WORKDIR}"

echo "[2/6] Downloading Ubuntu base image if needed..."
if [ ! -f "${BASE_IMG}" ]; then
  # Download to a temporary name so an interrupted transfer is never mistaken for a
  # complete base image on the next run.
  curl -fL --retry 5 --retry-connrefused --retry-delay 2 -o "${BASE_IMG}.part" "${BASE_IMG_URL}"
  mv -f "${BASE_IMG}.part" "${BASE_IMG}"
fi

# Verify the base image against the upstream SHA256SUMS entry when supplied
# (CI passes the amd64 checksum it already read for cache-keying). Runs whether
# the image was just downloaded or restored from cache, pinning the exact
# upstream artifact recorded in provenance.
if [ -n "${BASE_IMG_SHA256:-}" ]; then
  echo "Verifying base image against upstream SHA256 ${BASE_IMG_SHA256}..."
  echo "${BASE_IMG_SHA256}  ${BASE_IMG}" | sha256sum -c -
fi

echo "[3/6] Creating fresh golden qcow2..."
cp "${BASE_IMG}" "${GOLD_IMG}"
qemu-img resize "${GOLD_IMG}" "${DISK_SIZE}"

echo "[4/6] Creating cloud-init seed ISO..."
rm -rf "${SEED_ISO}" "${UEFI_VARS}" "${SEED_DIR}"
render_cloud_init "${CLOUD_INIT_DIR}" "${SEED_DIR}"
mkisofs \
  -output "${SEED_ISO}" \
  -volid cidata \
  -joliet \
  -rock \
  -graft-points \
  user-data="${SEED_DIR}/user-data" \
  meta-data="${SEED_DIR}/meta-data" >/dev/null
rm -rf "${SEED_DIR}"
cp "${QEMU_UEFI_VARS_TEMPLATE}" "${UEFI_VARS}"

echo "[5/6] Booting QEMU to bake the image..."
# cache=unsafe: the guest's flushes are not forwarded to the host, which makes the
# package installs much faster. Safe here because the disk is rebuilt from the base
# image on every bake and QEMU still writes everything out when the VM powers off; only
# a host crash mid-bake could lose data, and that bake is lost anyway.
# The console is copied to a log so the guest's result line can be checked afterwards.
qemu_status=0
${qemu_timeout[@]+"${qemu_timeout[@]}"} qemu-system-x86_64 \
  -machine q35 \
  -accel "${QEMU_ACCEL}" \
  ${qemu_cpu_args[@]+"${qemu_cpu_args[@]}"} \
  -smp "${QEMU_SMP}" \
  -m "${QEMU_MEM}" \
  -drive if=pflash,format=raw,readonly=on,file="${QEMU_UEFI_CODE}" \
  -drive if=pflash,format=raw,file="${UEFI_VARS}" \
  -drive file="${GOLD_IMG}",if=virtio,cache=unsafe,discard=unmap,detect-zeroes=unmap \
  -drive file="${SEED_ISO}",format=raw,if=virtio \
  -netdev user,id=net0 \
  -device virtio-net-pci,netdev=net0 \
  -nographic 2>&1 | tee "${BAKE_LOG}" || qemu_status=$?
rm -f "${SEED_ISO}" "${UEFI_VARS}"

if [ "${qemu_status}" -ne 0 ]; then
  if [ "${qemu_status}" -eq 124 ]; then
    echo "Bake failed: the VM was still running after ${BAKE_TIMEOUT} (BAKE_TIMEOUT) and was stopped" >&2
  else
    echo "Bake failed: QEMU exited with status ${qemu_status}" >&2
  fi
  rm -f "${GOLD_IMG}"
  exit 1
fi

# The VM powers off after a failed bootstrap too, so a clean QEMU exit proves nothing:
# only the result line the bootstrap script prints as its last step does.
if ! grep -q 'CONTAINERDISK_BAKE_RESULT=ok' "${BAKE_LOG}"; then
  echo "Bake failed: the guest did not report success (see the console output above, also in ${BAKE_LOG})" >&2
  rm -f "${GOLD_IMG}"
  exit 1
fi

echo "[6/6] Sparsify + compress golden qcow2..."
qemu-img convert -O qcow2 -c -o compat=1.1 "${GOLD_IMG}" "${GOLD_IMG}.min"
mv -f "${GOLD_IMG}.min" "${GOLD_IMG}"
qemu-img info "${GOLD_IMG}"

echo "Golden image baked at ${GOLD_IMG}"
