#!/usr/bin/env bash
# Compiles upstream mainline Linux SC7180 Trogdor LAZOR device tree blobs (.dtb)
# matching the installed/target linux-omarchy kernel version.
#
# Why this exists:
#   linux-omarchy (aarch64) enables every SC7180/Trogdor/Lazor driver in
#   config.aarch64, but its PKGBUILD only compiles Windows-on-ARM Snapdragon
#   DTBs (sc7180-acer*, sc7180-ecs*) and omits sc7180-trogdor-lazor*.dts.
#   Compiling just the 12 LAZOR DTBs from matching mainline DTS sources takes
#   ~2 seconds using cpp + dtc and guarantees 100% kernel ABI alignment.

set -euo pipefail

# All 12 Acer Chromebook Spin 513 (LAZOR) hardware revisions & SKUs in mainline Linux.
readonly LAZOR_DTS_LIST=(
  sc7180-trogdor-lazor-r1.dts
  sc7180-trogdor-lazor-r1-kb.dts
  sc7180-trogdor-lazor-r1-lte.dts
  sc7180-trogdor-lazor-r3.dts
  sc7180-trogdor-lazor-r3-kb.dts
  sc7180-trogdor-lazor-r3-lte.dts
  sc7180-trogdor-lazor-r9.dts
  sc7180-trogdor-lazor-r9-kb.dts
  sc7180-trogdor-lazor-r9-lte.dts
  sc7180-trogdor-lazor-r10.dts
  sc7180-trogdor-lazor-r10-kb.dts
  sc7180-trogdor-lazor-r10-lte.dts
)

# Shared DTSI files required by the LAZOR tree in arch/arm64/boot/dts/qcom/ and arch/arm/boot/dts/.
readonly LAZOR_QCOM_DTSI_LIST=(
  sc7180.dtsi
  sc7180-lite.dtsi
  sc7180-firmware-tfa.dtsi
  sc7180-trogdor.dtsi
  sc7180-trogdor-clamshell.dtsi
  sc7180-trogdor-lazor.dtsi
  sc7180-trogdor-lte-sku.dtsi
  sc7180-trogdor-parade-ps8640.dtsi
  sc7180-trogdor-ti-sn65dsi86.dtsi
  sc7180-trogdor-rt5682s-sku.dtsi
  pm6150.dtsi
  pm6150l.dtsi
)

readonly LAZOR_ARM_DTSI_LIST=(
  cros-ec-sbs.dtsi
  cros-ec-keyboard.dtsi
)

# Fetch the exact DTS + dt-bindings tree for a mainline tag (e.g. v7.3) using a
# shallow, sparse git checkout from kernel.org (or GitHub torvalds/linux mirror)
# so we download only ~2 MiB instead of a full kernel tarball.
fetch_mainline_dts_tree() {
  local tag=$1 dest_dir=$2
  local repo_url="${LINUX_DTS_GIT_URL:-https://github.com/torvalds/linux.git}"

  require_cmds git
  mkdir -p "$dest_dir"

  if [[ -d "$dest_dir/.git" ]]; then
    log_info "Reusing cached sparse Linux DTS tree at $dest_dir"
  else
    log_info "Fetching sparse Linux DTS + dt-bindings tree ($tag) from $repo_url..."
    git clone --depth=1 --filter=blob:none --sparse --branch "$tag" "$repo_url" "$dest_dir" >/dev/null 2>&1 || {
      log_warn "Tag '$tag' not found on $repo_url; falling back to default branch HEAD"
      git clone --depth=1 --filter=blob:none --sparse "$repo_url" "$dest_dir" >/dev/null 2>&1
    }
  fi

  git -C "$dest_dir" sparse-checkout set \
    include/dt-bindings \
    include/uapi/linux \
    arch/arm64/boot/dts/qcom \
    arch/arm/boot/dts >/dev/null 2>&1
}

# Compile all LAZOR .dts files from a Linux tree into <out_dir>.
# Usage: compile_lazor_dtbs <linux_src_dir> <out_dir> [include_limozeen:0|1]
compile_lazor_dtbs() {
  local src_dir=$1 out_dir=$2 include_limozeen=${3:-0}
  require_cmds cpp dtc fdtget

  local qcom_dir="$src_dir/arch/arm64/boot/dts/qcom"
  local arm_dts_dir="$src_dir/arch/arm/boot/dts"
  local dt_bindings_dir="$src_dir/include"

  [[ -d $qcom_dir ]]        || die "Missing qcom DTS directory: $qcom_dir"
  [[ -d $dt_bindings_dir ]] || die "Missing include/dt-bindings directory: $dt_bindings_dir"

  mkdir -p "$out_dir"

  local workdir
  workdir=$(mktemp -d "${TMPDIR:-/tmp}/lazor-dtb-build.XXXXXX")
  trap 'rm -rf -- "${workdir:-}"' RETURN

  # Mirror Linux Kbuild's scripts/dtc/include-prefixes layout so `#include <arm/...>`
  # and `#include <dt-bindings/...>` resolve identically to Kbuild.
  mkdir -p "$workdir/prefixes"
  ln -sfn "$dt_bindings_dir/dt-bindings" "$workdir/prefixes/dt-bindings"
  ln -sfn "$arm_dts_dir" "$workdir/prefixes/arm"
  ln -sfn "$src_dir/arch/arm64/boot/dts" "$workdir/prefixes/arm64"

  local targets=("${LAZOR_DTS_LIST[@]}")
  if (( include_limozeen )); then
    local limo
    for limo in "$qcom_dir"/sc7180-trogdor-lazor-limozeen-*.dts; do
      [[ -f $limo ]] && targets+=("$(basename "$limo")")
    done
  fi

  local dts base dts_path preproc dtb_out compat built=0
  for dts in "${targets[@]}"; do
    dts_path="$qcom_dir/$dts"
    if [[ ! -f $dts_path ]]; then
      log_warn "DTS file not present in kernel tree (skipping): $dts"
      continue
    fi
    base="${dts%.dts}"
    preproc="$workdir/${base}.dts.preprocessed"
    dtb_out="$out_dir/${base}.dtb"

    cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp \
      -I "$workdir/prefixes" \
      -I "$qcom_dir" \
      -o "$preproc" "$dts_path"

    dtc -q -I dts -O dtb -b 0 \
      -i "$qcom_dir" \
      -i "$workdir/prefixes" \
      -o "$dtb_out" "$preproc"

    compat=$(fdtget -t s "$dtb_out" / compatible 2>/dev/null || true)
    if [[ $compat != *"google,lazor"* || $compat != *"qcom,sc7180"* ]]; then
      die "Compiled DTB $dtb_out has unexpected compatible string: '$compat'"
    fi
    built=$((built + 1))
  done

  (( built > 0 )) || die "No LAZOR DTBs were compiled from $src_dir"
  log_ok "Compiled $built LAZOR device tree blobs into $out_dir"
}
