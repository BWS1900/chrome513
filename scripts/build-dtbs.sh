#!/usr/bin/env bash
# Standalone CLI to fetch mainline Linux DTS sources and compile all Acer
# Chromebook Spin 513 (LAZOR) .dtb files.

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=scripts/lib/dtb-builder.sh
source "$SCRIPT_DIR/lib/dtb-builder.sh"

KERNEL_TAG="${KERNEL_TAG:-v7.3}"
OUT_DIR="${OUT_DIR:-$SCRIPT_DIR/../build/dtbs}"
CACHE_DIR="${CACHE_DIR:-$SCRIPT_DIR/../build/linux-dts-cache}"
SRC_DIR=""
INCLUDE_LIMOZEEN=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --tag TAG            Mainline Linux git tag matching linux-omarchy (default: $KERNEL_TAG)
  --src-dir DIR        Use an existing Linux source tree instead of fetching from git
  --out-dir DIR        Output directory for compiled .dtb files (default: $OUT_DIR)
  --cache-dir DIR      Cache directory for sparse git checkout (default: $CACHE_DIR)
  --include-limozeen   Also compile Acer 511 (limozeen) LAZOR derivative DTBs
  -h, --help           Show this help message
EOF
}

while (( $# > 0 )); do
  case "$1" in
    --tag)              KERNEL_TAG=$2; shift 2 ;;
    --src-dir)          SRC_DIR=$2; shift 2 ;;
    --out-dir)          OUT_DIR=$2; shift 2 ;;
    --cache-dir)        CACHE_DIR=$2; shift 2 ;;
    --include-limozeen) INCLUDE_LIMOZEEN=1; shift ;;
    -h|--help)          usage; exit 0 ;;
    *)                  die "Unknown argument: $1" ;;
  esac
done

if [[ -z $SRC_DIR ]]; then
  SRC_DIR="$CACHE_DIR/$KERNEL_TAG"
  fetch_mainline_dts_tree "$KERNEL_TAG" "$SRC_DIR"
fi

compile_lazor_dtbs "$SRC_DIR" "$OUT_DIR" "$INCLUDE_LIMOZEEN"
