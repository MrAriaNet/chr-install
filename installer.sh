#!/bin/bash
# MikroTik CHR installer for Ubuntu and AlmaLinux.
# WARNING: This script overwrites the boot disk and reboots the machine.

set -euo pipefail

VERSION="${VERSION:-7.25.2}"
WORKDIR="/root/chr-install"
MOUNTPOINT="/mnt"
IMG_ZIP="${WORKDIR}/chr.img.zip"
IMG="${WORKDIR}/chr.img"
ARCH="$(uname -m)"
PKG_FAMILY=""
SELINUX_WAS_ENFORCING=0
MOUNTED=0

die() {
  echo "ERROR: $*" >&2
  exit 1
}

cleanup() {
  if [[ "${MOUNTED}" -eq 1 ]]; then
    umount "${MOUNTPOINT}" 2>/dev/null || true
    MOUNTED=0
  fi
  if [[ "${SELINUX_WAS_ENFORCING}" -eq 1 ]] && command -v setenforce >/dev/null 2>&1; then
    setenforce 1 2>/dev/null || true
  fi
}

trap cleanup EXIT

require_root() {
  if [[ "$(id -u)" -ne 0 ]]; then
    die "This script must be run as root."
  fi
}

detect_os() {
  if [[ ! -f /etc/os-release ]]; then
    die "Cannot detect OS: /etc/os-release is missing."
  fi

  # shellcheck disable=SC1091
  . /etc/os-release

  local id="${ID:-}"
  local like="${ID_LIKE:-}"

  case "${id}" in
    ubuntu|debian)
      PKG_FAMILY="debian"
      ;;
    almalinux|rocky|centos|rhel|fedora)
      PKG_FAMILY="rhel"
      ;;
    *)
      if [[ " ${like} " == *" debian "* ]] || [[ " ${like} " == *" ubuntu "* ]]; then
        PKG_FAMILY="debian"
      elif [[ " ${like} " == *" rhel "* ]] || [[ " ${like} " == *" fedora "* ]] || [[ " ${like} " == *" centos "* ]]; then
        PKG_FAMILY="rhel"
      else
        die "Unsupported OS '${id}'. Supported: Ubuntu and AlmaLinux (RHEL family)."
      fi
      ;;
  esac

  echo "Detected OS: ${PRETTY_NAME:-$id} (${PKG_FAMILY} packages)"
}

pkg_install() {
  local packages=("$@")
  [[ "${#packages[@]}" -eq 0 ]] && return 0

  echo "Installing packages: ${packages[*]}"
  case "${PKG_FAMILY}" in
    debian)
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -y
      apt-get install -y "${packages[@]}"
      ;;
    rhel)
      if command -v dnf >/dev/null 2>&1; then
        dnf install -y "${packages[@]}"
      elif command -v yum >/dev/null 2>&1; then
        yum install -y "${packages[@]}"
      else
        die "Neither dnf nor yum is available."
      fi
      ;;
    *)
      die "Unknown package family: ${PKG_FAMILY}"
      ;;
  esac
}

ca_bundle_present() {
  [[ -f /etc/ssl/certs/ca-certificates.crt ]] \
    || [[ -f /etc/pki/tls/certs/ca-bundle.crt ]] \
    || [[ -f /etc/ssl/ca-bundle.pem ]]
}

# Append a package name once. `missing` is dynamically scoped from the caller.
queue_package() {
  local package="$1"
  local existing
  for existing in "${missing[@]+"${missing[@]}"}"; do
    if [[ "${existing}" == "${package}" ]]; then
      return 0
    fi
  done
  missing+=("${package}")
}

ensure_base_tools() {
  local missing=()
  local cmd package

  echo "Checking required programs..."

  # command:package — names match on Ubuntu (apt) and AlmaLinux (dnf/yum).
  # awk's package is gawk, but an existing awk (for example mawk) is enough.
  for pair in \
    curl:curl \
    gunzip:gzip \
    unzip:unzip \
    awk:gawk \
    find:findutils \
    sfdisk:util-linux \
    mount:util-linux \
    losetup:util-linux \
    findmnt:util-linux \
    lsblk:util-linux \
    dd:coreutils \
    od:coreutils
  do
    cmd="${pair%%:*}"
    package="${pair##*:}"
    if command -v "${cmd}" >/dev/null 2>&1; then
      continue
    fi
    echo "  ${cmd}: not installed (${package})"
    queue_package "${package}"
  done

  if ! ca_bundle_present; then
    echo "  ca-certificates: not installed (ca-certificates)"
    queue_package ca-certificates
  fi

  if [[ "${#missing[@]}" -eq 0 ]]; then
    echo "All required programs are already installed."
    return 0
  fi

  pkg_install "${missing[@]}"

  for pair in \
    curl:curl \
    gunzip:gzip \
    unzip:unzip \
    awk:gawk \
    find:findutils \
    sfdisk:util-linux \
    mount:util-linux \
    losetup:util-linux \
    findmnt:util-linux \
    lsblk:util-linux \
    dd:coreutils \
    od:coreutils
  do
    cmd="${pair%%:*}"
    command -v "${cmd}" >/dev/null 2>&1 || die "Required command '${cmd}' is still missing after package install."
  done
  ca_bundle_present || die "CA certificates are still missing after package install."
}

ensure_command() {
  local cmd="$1"
  local package="$2"
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    pkg_install "${package}"
  fi
  command -v "${cmd}" >/dev/null 2>&1 || die "Required command '${cmd}' is still missing after package install."
}

image_url() {
  if [[ "${ARCH}" == "aarch64" || "${ARCH}" == "arm64" ]]; then
    echo "https://download.mikrotik.com/routeros/${VERSION}/chr-${VERSION}-arm64.img.zip"
  else
    echo "https://download.mikrotik.com/routeros/${VERSION}/chr-${VERSION}.img.zip"
  fi
}

check_space() {
  mkdir -p "${WORKDIR}"
  local available_kb
  available_kb="$(df -Pk "${WORKDIR}" | awk 'NR==2 {print $4}')"
  # CHR images are a few hundred MB; keep a conservative 1.5 GiB free.
  local need_kb=1572864
  if [[ -z "${available_kb}" ]] || [[ "${available_kb}" -lt "${need_kb}" ]]; then
    die "Not enough free space in ${WORKDIR}. Need at least 1.5 GiB."
  fi
}

download_image() {
  local url
  url="$(image_url)"
  echo "Detected architecture: ${ARCH}"
  echo "Downloading: ${url}"
  curl -fL --retry 3 --retry-delay 2 -o "${IMG_ZIP}" "${url}"
}

file_kind() {
  # Prefer the file(1) magic when available; fall back to gzip/ZIP signatures.
  if command -v file >/dev/null 2>&1; then
    local desc
    desc="$(file -b "${IMG_ZIP}")"
    case "${desc}" in
      *gzip*|*Gzip*)
        echo "gzip"
        return
        ;;
      *Zip*|*ZIP*)
        echo "zip"
        return
        ;;
    esac
  fi

  local magic
  magic="$(od -An -N4 -tx1 "${IMG_ZIP}" | tr -d ' \n')"
  case "${magic}" in
    1f8b*)
      echo "gzip"
      ;;
    504b0304)
      echo "zip"
      ;;
    *)
      die "Unrecognized archive format for ${IMG_ZIP} (magic=${magic})."
      ;;
  esac
}

extract_image() {
  local kind
  kind="$(file_kind)"
  echo "Archive format: ${kind}"
  rm -f "${IMG}"

  case "${kind}" in
    gzip)
      gunzip -c "${IMG_ZIP}" > "${IMG}"
      ;;
    zip)
      ensure_command unzip unzip
      # Extract into workdir; MikroTik archives contain a single .img
      unzip -o "${IMG_ZIP}" -d "${WORKDIR}"
      local found
      found="$(find "${WORKDIR}" -maxdepth 1 -type f -name '*.img' ! -name 'chr.img' | head -n 1 || true)"
      if [[ -n "${found}" ]]; then
        mv -f "${found}" "${IMG}"
      fi
      [[ -f "${IMG}" ]] || die "ZIP archive did not contain a .img file."
      ;;
    *)
      die "Unsupported archive kind: ${kind}"
      ;;
  esac

  [[ -s "${IMG}" ]] || die "Extracted image is empty: ${IMG}"
  echo "Image ready: ${IMG} ($(du -h "${IMG}" | awk '{print $1}'))"
}

selinux_relax() {
  if command -v getenforce >/dev/null 2>&1; then
    if [[ "$(getenforce 2>/dev/null || true)" == "Enforcing" ]]; then
      echo "Temporarily setting SELinux to Permissive for image mount."
      setenforce 0
      SELINUX_WAS_ENFORCING=1
    fi
  fi
}

partition_offsets() {
  # sfdisk -d prints "start= N," in 512-byte sectors.
  sfdisk -d "${IMG}" 2>/dev/null | awk -F'[,= ]+' '
    /start=/ {
      for (i = 1; i <= NF; i++) {
        if ($i == "start") {
          print $(i + 1) * 512
        }
      }
    }
  '
}

mount_rw_partition() {
  mkdir -p "${MOUNTPOINT}"
  local offsets offset
  mapfile -t offsets < <(partition_offsets)

  if [[ "${#offsets[@]}" -eq 0 ]]; then
    die "No partitions found in ${IMG}."
  fi

  echo "Trying partition offsets: ${offsets[*]}"
  for offset in "${offsets[@]}"; do
    if mount -o "loop,offset=${offset}" "${IMG}" "${MOUNTPOINT}" 2>/dev/null; then
      MOUNTED=1
      if [[ -d "${MOUNTPOINT}/rw" ]]; then
        echo "Mounted RW partition at offset ${offset}."
        return 0
      fi
      umount "${MOUNTPOINT}" 2>/dev/null || true
      MOUNTED=0
    fi
  done

  die "Could not find a mounted partition containing the rw directory."
}

write_autorun() {
  cat > "${MOUNTPOINT}/rw/autorun.scr" <<'EOF'
:do {:delay 60s} on-error {}
:do {/ip dhcp-client/add add-default-route=yes use-peer-dns=yes use-peer-ntp=yes interface=ether1 dhcp-options=hostname,clientid} on-error {}
:do {/ip dhcp-client/add add-default-route=yes use-peer-dns=yes use-peer-ntp=yes interface=ether2 dhcp-options=hostname,clientid} on-error {}
:do {/ip dhcp-client/add add-default-route=yes use-peer-dns=yes use-peer-ntp=yes interface=ether3 dhcp-options=hostname,clientid} on-error {}
:do {/ip dhcp-client/add add-default-route=yes use-peer-dns=yes use-peer-ntp=yes interface=ether4 dhcp-options=hostname,clientid} on-error {}
:do {/ip dhcp-client/add add-default-route=yes use-peer-dns=yes use-peer-ntp=yes interface=ether5 dhcp-options=hostname,clientid} on-error {}
EOF
  sync
  echo "Wrote ${MOUNTPOINT}/rw/autorun.scr"
}

resolve_target_disk() {
  local disk=""

  if [[ -n "${DISK:-}" ]]; then
    disk="${DISK}"
    if [[ "${disk}" != /dev/* ]]; then
      disk="/dev/${disk}"
    fi
  else
    local root_src
    root_src="$(findmnt -n -o SOURCE /)"
    [[ -n "${root_src}" ]] || die "Could not determine the root filesystem device."

    # Walk parents from the root source until we reach TYPE=disk (handles LVM).
    disk="$(lsblk -n -s -p -o NAME,TYPE "${root_src}" 2>/dev/null | awk '$2 == "disk" {print $1; exit}')"

    # Fallback: climb PKNAME until a disk-type block device is found.
    if [[ -z "${disk}" ]]; then
      local current="${root_src}"
      local pk type
      while [[ -n "${current}" ]]; do
        type="$(lsblk -n -o TYPE "${current}" 2>/dev/null | head -n 1 || true)"
        if [[ "${type}" == "disk" ]]; then
          disk="${current}"
          [[ "${disk}" == /dev/* ]] || disk="/dev/${disk}"
          break
        fi
        pk="$(lsblk -n -o PKNAME "${current}" 2>/dev/null | head -n 1 || true)"
        [[ -n "${pk}" ]] || break
        current="/dev/${pk}"
      done
    fi
  fi

  [[ -n "${disk}" ]] || die "Could not resolve the target boot disk."
  [[ -b "${disk}" ]] || die "Target disk is not a block device: ${disk}"

  echo "${disk}"
}

enable_sysrq() {
  if [[ -w /proc/sys/kernel/sysrq ]]; then
    echo 1 > /proc/sys/kernel/sysrq
  fi
}

write_and_reboot() {
  local target_disk="$1"

  echo "========================================"
  echo "Target disk: ${target_disk}"
  echo "This will overwrite ${target_disk} with MikroTik CHR ${VERSION}."
  echo "========================================"

  if [[ "${MOUNTED}" -eq 1 ]]; then
    umount "${MOUNTPOINT}"
    MOUNTED=0
  fi

  # Restore SELinux before the destructive write; the running OS is about to be replaced.
  if [[ "${SELINUX_WAS_ENFORCING}" -eq 1 ]] && command -v setenforce >/dev/null 2>&1; then
    setenforce 1 2>/dev/null || true
    SELINUX_WAS_ENFORCING=0
  fi

  enable_sysrq

  # Remount filesystems read-only via Magic SysRq so dd reads chr.img from page cache.
  echo u > /proc/sysrq-trigger
  sleep 2

  echo "Writing CHR image to ${target_disk}..."
  dd if="${IMG}" of="${target_disk}" bs=4M oflag=sync status=progress

  echo s > /proc/sysrq-trigger
  sleep 2

  echo "Rebooting..."
  echo b > /proc/sysrq-trigger
  sleep 3

  # Fallback if sysrq reboot is disabled or ignored.
  reboot -f || true
  sleep 5
  die "Reboot did not complete. Please reboot the machine manually."
}

main() {
  require_root
  detect_os
  ensure_base_tools
  check_space
  download_image
  extract_image

  local target_disk
  target_disk="$(resolve_target_disk)"

  selinux_relax
  mount_rw_partition
  write_autorun
  write_and_reboot "${target_disk}"
}

main "$@"
