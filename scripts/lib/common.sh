#!/usr/bin/env bash
# Shared logging, safety, and environment helpers for chrome513 scripts.

set -euo pipefail

readonly C_RESET='\033[0m'
readonly C_BOLD='\033[1m'
readonly C_GREEN='\033[0;32m'
readonly C_YELLOW='\033[0;33m'
readonly C_RED='\033[0;31m'
readonly C_CYAN='\033[0;36m'

log_info()  { printf '%b[INFO]%b  %s\n' "$C_CYAN"   "$C_RESET" "$*" >&2; }
log_ok()    { printf '%b[OK]%b    %s\n' "$C_GREEN"  "$C_RESET" "$*" >&2; }
log_warn()  { printf '%b[WARN]%b  %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
log_error() { printf '%b[ERROR]%b %s\n' "$C_RED"    "$C_RESET" "$*" >&2; }

die() {
  log_error "$*"
  exit 1
}

require_root() {
  if (( EUID != 0 )); then
    die "This script must be run as root (try: sudo $0 $*)"
  fi
}

require_cmds() {
  local missing=()
  local cmd
  for cmd in "$@"; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
      missing+=("$cmd")
    fi
  done
  if (( ${#missing[@]} > 0 )); then
    die "Missing required command(s): ${missing[*]}"
  fi
}

# Verify a raw arm64 Linux Image carries the little-endian "ARMd" magic at offset 56.
is_raw_arm64_kernel_image() {
  local image=$1
  [[ -f $image ]] || return 1
  local magic
  magic=$(dd if="$image" bs=1 skip=56 count=4 status=none | od -An -tx1 | tr -d ' \n')
  [[ $magic == "41524d64" ]]
}

# Format byte count in human-readable MiB.
format_mib() {
  awk -v b="$1" 'BEGIN { printf "%.1f MiB", b / 1048576 }'
}

# Return the ChromeOS partition path for disk + partition number (handles mmcblk/nvme/loop `pN` vs sd `N`).
part_path() {
  local disk=$1 num=$2
  case "$disk" in
    *[0-9]) printf '%sp%s\n' "$disk" "$num" ;;
    *)      printf '%s%s\n'  "$disk" "$num" ;;
  esac
}
