# Ubuntu NVIDIA ContainerDisk for KubeVirt

[![Total downloads](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fipitio.github.io%2Fbackage%2Figladun%2Fubuntu-nvidia-containerdisk%2Fubuntu-nvidia-containerdisk.json&query=%24.downloads&label=downloads&color=blue)](https://github.com/igladun/ubuntu-nvidia-containerdisk/pkgs/container/ubuntu-nvidia-containerdisk)
[![Build And Publish](https://github.com/igladun/ubuntu-nvidia-containerdisk/actions/workflows/build-and-publish.yml/badge.svg)](https://github.com/igladun/ubuntu-nvidia-containerdisk/actions/workflows/build-and-publish.yml)

Boot GPU-passthrough VMs with a working `nvidia-smi` — NVIDIA drivers and the CUDA dev toolkit are pre-baked into the image, so there are no first-boot installs.

This repo bakes Ubuntu cloud images into [KubeVirt](https://kubevirt.io/) `containerDisk` images (a qcow2 shipped inside an OCI image) and publishes them to GHCR, one image per supported Ubuntu LTS release.

## What's inside

| Image tag | Ubuntu | NVIDIA driver | Kernel module | CUDA dev toolkit | Definition |
|---|---|---|---|---|---|
| `22.04` | 22.04 LTS (Jammy) | 580.196.11 | proprietary | 13.0 | [`releases/jammy.env`](releases/jammy.env) |
| `24.04` (also `latest`) | 24.04 LTS (Noble) | 580.178.04 | proprietary | 13.0 | [`releases/noble.env`](releases/noble.env) |
| `26.04` | 26.04 LTS (Resolute) | 620.70.10 | open | 13.5 | [`releases/resolute.env`](releases/resolute.env) |
| `26.04-580` | 26.04 LTS (Resolute) | 580.196.07 (from Ubuntu's archive) | proprietary | 13.3 | [`releases/resolute-580.env`](releases/resolute-580.env) |

Notes on the 26.04 images:

- NVIDIA's apt repo for Ubuntu 26.04 starts at driver branch 595, ships only the open kernel module (Turing / RTX 20 / GTX 16 series and newer GPUs) and carries CUDA 13.3 and later. The `26.04` image pairs driver 620 with its native CUDA 13.5.
- `26.04-580` is for workloads that need the 580 branch. Its driver comes from Ubuntu's own archive, which packages 580 for 26.04's kernels, pinned to an exact build like the other images. CUDA 13.0 is not published for 26.04, so it ships 13.3, the oldest available; that runs on a 580 driver under CUDA's minor-version compatibility, without the features that need a newer driver.

Standard support for Ubuntu 22.04 ends in April 2027, after which its archive only gets security updates through Ubuntu Pro.

All images have:

- **NVIDIA driver, headless** — kernel modules preloaded, GPU-gated systemd load (modules load only when a GPU is present), `nvidia-smi` included
- **CUDA dev toolkit without Nsight** (`cuda-compiler`, `cuda-libraries-dev`, `cuda-command-line-tools`, `cuda-nvml-dev`) — `nvcc`, headers, dev libraries and CLI tools (plus the runtime), with `nvcc` on `PATH` via `/etc/profile.d/cuda.sh`. Nsight Compute/Systems are left out on purpose: their bundled Go binaries carry CVEs only NVIDIA can rebuild away.
- **NVIDIA Container Toolkit**
- **cloud-init** ready; SSH host keys are stripped from the image and regenerated on each VM's first boot
- Ubuntu security updates applied at bake time on top of the latest upstream cloud image, including the release's newest kernel: the NVIDIA module is built for that kernel and the cloud image's own kernel is removed
- Single pinned kernel: the kernel metapackages are removed, so the VM cannot install or boot a kernel that lacks the NVIDIA module. Kernel updates arrive only by pulling a newer image.
- 100 GiB virtual disk, sparsified and compressed qcow2
- `/etc/containerdisk-release` — the settings the image was baked with (driver and CUDA versions, CUDA profile, container toolkit)

## Quick start

Reference the image directly as a `containerDisk` volume:

```yaml
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: gpu-vm
spec:
  running: true
  template:
    spec:
      domain:
        devices:
          disks:
            - name: rootdisk
              disk:
                bus: virtio
        # attach a GPU via a permitted hostDevice / gpus entry as configured on your cluster
      volumes:
        - name: rootdisk
          containerDisk:
            # In production pin the digest instead of the tag:
            #   image: ghcr.io/igladun/ubuntu-nvidia-containerdisk@sha256:<digest>
            # "Verify what you pull" below shows how to get and verify the digest.
            # Ubuntu 24.04; see "What's inside" for the other image tags.
            image: ghcr.io/igladun/ubuntu-nvidia-containerdisk:24.04
```

## Tags

Every image has its own tags, named after the Ubuntu version, plus a variant when a release has more than one image:

| Tag | Meaning |
|---|---|
| `22.04` | Latest Ubuntu 22.04 build from the default branch |
| `24.04` | Latest Ubuntu 24.04 build from the default branch |
| `26.04` | Latest Ubuntu 26.04 build from the default branch |
| `26.04-580` | Latest Ubuntu 26.04 build with the 580 driver branch |
| `<version>-nvidia-<driver>` | Latest build for that Ubuntu version carrying that NVIDIA driver version, e.g. `26.04-nvidia-620.70.10` (the `26.04` image) and `26.04-nvidia-580.196.07` (the `26.04-580` image) |
| `<tag>-sha-<short>` | Immutable build of that image for a specific commit, e.g. `26.04-sha-1a2b3c4` |
| `<tag>-v*` | Release build of that image from a `v*` git tag, e.g. `26.04-580-v1.2.0` |

The driver version in the `-nvidia-` tag is read from the baked disk, not from configuration, so it always names the driver that is really in the image: it changes by itself when a pin is bumped and when a build overrides the driver. A driver tag stops moving once its image has gone on to a newer driver.

The unprefixed tags from before there was more than one release still exist and still mean Ubuntu 24.04: `latest`, `main`, `sha-<short>` and `v*`. They follow the release marked `DEFAULT_RELEASE=true` under [`releases/`](releases/); prefer the versioned tags in new manifests.

## Build locally

Needs `curl`, `genisoimage` (or another `mkisofs` provider), `qemu-system-x86_64`, `qemu-img`, OVMF firmware, and Docker with Buildx. Pass the image as a version, codename or image tag (`26.04`, `noble`, `26.04-580`); without one it builds Ubuntu 24.04:

```bash
./scripts/build-image.sh 26.04
```

The bake uses hardware KVM acceleration when `/dev/kvm` is writable and falls back to software emulation otherwise. `./scripts/bake-image.sh <image>` runs only the bake and leaves `out/ubuntu-<name>-golden.qcow2`, where `<name>` is the definition's file name under `releases/`.

Useful environment overrides:

| Variable | Default | Purpose |
|---|---|---|
| `UBUNTU_RELEASE` | `noble` | Image to build when no argument is given (`22.04`, `24.04`, `26.04`, `26.04-580`, or a codename) |
| `SKIP_BAKE` | `false` | Reuse the existing `out/ubuntu-<name>-golden.qcow2` and only rebuild the OCI image |
| `PUSH_IMAGE` | `false` | Push the image instead of loading it into the local Docker daemon |
| `IMAGE_TAG` | `ghcr.io/igladun/ubuntu-nvidia-containerdisk:<image tag>` (`:latest` for 24.04) | Tag to build |
| `DISK_SIZE` | `100G` | Virtual disk size of the baked qcow2 |
| `QEMU_SMP` / `QEMU_MEM` | all host CPUs / `8192` | vCPUs and MiB of RAM given to the bake VM |
| `BAKE_TIMEOUT` | `90m` with KVM, none without | Stops a bake VM that is still running after this long (`0` = no limit) |

If the bootstrap inside the bake VM fails, the VM powers off and the script exits non-zero straight away; the VM's console output is kept in `out/bake-<name>.log`.

### Building in CI on demand

The publish workflow builds every image on pushes to `main`, on `v*` tags and every Monday. To start it by hand, optionally for one image only:

```bash
gh workflow run build-and-publish.yml --ref main -f release=26.04
```

`release` takes a version, codename or image tag (`26.04`, `noble`, `26.04-580`) or `all` (the default); `-f force_bake=true` ignores the bake cache. See [Custom images](#custom-images) for the other inputs.

### Custom images

The standard images are defined by the files under `releases/`. Any single build can change these settings without editing a file:

| Setting | Values | Default |
|---|---|---|
| `NVIDIA_DRIVER_SOURCE` | `nvidia-repo` (NVIDIA's apt repo), `ubuntu-archive` (Ubuntu's own driver packages, which include branches NVIDIA's repo lacks for a release) | the image's source |
| `NVIDIA_DRIVER_VERSION` | full apt version, e.g. `620.70.06-1ubuntu1`; with `ubuntu-archive` also a bare branch such as `580` (newest build at bake time) | the image's pin |
| `CUDA_VERSION` | a CUDA release in that repo, e.g. `13.4` | the image's pairing |
| `CUDA_PROFILE` | `dev` (runtime + compiler, headers, tools), `runtime` (libraries only), `none` (driver only) | `dev` |
| `CONTAINER_TOOLKIT` | `true`, `false` | `true` |
| `DISK_SIZE` | any `qemu-img` size, e.g. `50G` | `100G` |

Locally, set them in the environment:

```bash
CUDA_PROFILE=runtime CONTAINER_TOOLKIT=false DISK_SIZE=50G ./scripts/build-image.sh 26.04
```

For example, a 26.04 image on the 595 driver branch from Ubuntu's archive:

```bash
NVIDIA_DRIVER_SOURCE=ubuntu-archive NVIDIA_DRIVER_VERSION=595 CUDA_VERSION=13.3 ./scripts/build-image.sh 26.04
```

In CI, a manual run takes the same settings as inputs plus a `variant` name:

```bash
gh workflow run build-and-publish.yml --ref main -f release=26.04 -f variant=runtime -f cuda_profile=runtime
```

A custom image goes through the same vulnerability gate, SBOM and attestations, is always baked fresh, and is published only as `<image tag>-<variant>`, `<version>-<variant>-nvidia-<driver>` and `<image tag>-<variant>-sha-<short>` (here `26.04-runtime`), so it can never replace a standard tag. The driver and CUDA versions must exist in NVIDIA's repo for that release, and pairing a CUDA release with an older driver branch than its own is at your own risk. The driver-freshness check only watches the standard releases.

### Adding or changing an image

A standard image is one file, `releases/<name>.env`: the Ubuntu codename and version, NVIDIA's apt repo for it, the driver source and version, the CUDA release and, optionally, `CUDA_PROFILE` and `CONTAINER_TOOLKIT`. The build scripts, the publish workflow's build matrix and the driver-freshness check all read that directory, so a new Ubuntu release needs a new file and nothing else, and a driver or CUDA bump is a one-line change in the image's file.

An Ubuntu release can have several images: give the extra file an `IMAGE_VARIANT` (as [`releases/resolute-580.env`](releases/resolute-580.env) does) and it is built and published every week as `<version>-<variant>` alongside the main one.

## Security

Supply-chain hardening and continuous scanning are built into CI:

- **Build provenance** — every pushed digest carries a signed [SLSA build provenance attestation](https://docs.github.com/en/actions/how-tos/secure-your-work/use-artifact-attestations/use-artifact-attestations) proving it was built by this repository's workflow.
- **Attested SBOM** — every image ships a CycloneDX SBOM generated by [Trivy](https://github.com/aquasecurity/trivy), cryptographically attested against the image digest. The image is pushed by digest first and the tags are applied only after both attestations exist, so a tag never points at an unattested image.
- **Blocking vulnerability gate** — publishing fails if the baked disk — OS packages and bundled binaries alike — carries a fixable CRITICAL or HIGH CVE; nothing is pushed until the scan passes. Scoped, auto-expiring exceptions live in [`.trivyignore`](.trivyignore): each entry names the CVE, the binary it covers, why no fix can be applied yet, and an expiry date after which the gate fails again.
- **Driver freshness check** — the NVIDIA driver comes from NVIDIA's own apt repo, which the vulnerability scanner has no advisory data for, so a weekly [Driver Freshness](https://github.com/igladun/ubuntu-nvidia-containerdisk/actions/workflows/driver-freshness.yml) workflow fails whenever an image's driver repo (NVIDIA's, or Ubuntu's archive for `26.04-580`) carries a newer build on its pinned driver branch. Ubuntu's archive only lists the newest build, so for that image a stale pin also stops the bake, with a message naming the versions on offer, until the pin is bumped. Bumps follow [NVIDIA's security bulletins](https://www.nvidia.com/en-us/security/).
- **Fresh disk every week** — the scheduled Monday build always bakes from scratch (the bake cache key rotates weekly) and applies Ubuntu security updates, the release's newest kernel included, on top of the latest upstream cloud image. `v*` tag builds never use the cache at all. A failed scheduled build opens a "Scheduled publish failed" issue instead of failing silently.
- **Base-image integrity** — the upstream checksum file is verified against Canonical's cloud-image signing key before the Ubuntu cloud image is checked against it.
- **Nothing baked in** — no users, passwords or authorized keys; the SSH host keys generated during the bake are stripped and cloud-init regenerates them on each VM's first boot.
- **Pinned kernel** — the image keeps exactly one kernel, the release's newest kernel at bake time, with the NVIDIA module built for it; the kernel metapackages are removed, so a VM cannot install or boot a kernel that lacks the module. Kernel and driver fixes arrive by pulling a newer image; userland packages inside a running VM still receive Ubuntu security updates through `unattended-upgrades`.
- **Pinned actions** — all GitHub Actions are pinned to full-length commit SHAs, and the Dockerfile's base image is pinned by digest; Dependabot keeps both current.

Verify what you pull with the [GitHub CLI](https://cli.github.com/):

```sh
# SLSA build provenance: proves the image was built by this repo's CI.
# The output names the verified digest; pin that in your VM spec.
gh attestation verify oci://ghcr.io/igladun/ubuntu-nvidia-containerdisk:latest --owner igladun

# Signed CycloneDX SBOM for the same digest
gh attestation verify oci://ghcr.io/igladun/ubuntu-nvidia-containerdisk:latest \
  --owner igladun --predicate-type https://cyclonedx.org/bom

# Download the attestation bundles (including the SBOM) locally
gh attestation download oci://ghcr.io/igladun/ubuntu-nvidia-containerdisk:latest --owner igladun
```

To report a vulnerability, see [`SECURITY.md`](SECURITY.md).
