#!/usr/bin/env bash
# Depthcharge FIT image builder, vboot signer, and cgpt GPT partition library
# specifically tuned for Qualcomm SC7180 Trogdor / Acer Chromebook Spin 513 (LAZOR).
#
# Hardware constraints verified against depthcharge-tools boards.ini (qc7180/trogdor/lazor):
#   - Architecture:       arm64 (vboot --arch arm, mkimage -A arm64)
#   - FIT kernel type:    kernel_noload (patched via fdtput after mkimage)
#   - Kernel compression: lz4 (standard LZ4F frame `lz4 -z -9` decoded by Depthcharge ulz4fn) or lzma/none
#   - DTB compression:    none (loads-lz4-dtbs = False, loads-lzma-dtbs = False)
#   - Ramdisk:            embedded in FIT with compression = "none" (kernel decompresses zstd/gzip initramfs)
#   - Default config:     removed when >1 DTB is packed so Depthcharge strictly matches board compatible string
#   - Max image size:     512 MiB (depthcharge buffer), plus target KERN partition size check
#   - GPT Kernel GUID:    FE3A2A5D-4F32-41A7-B725-ACCC3285A309 (ChromeOS kernel)

set -euo pipefail

readonly CHROMEOS_KERNEL_GUID="FE3A2A5D-4F32-41A7-B725-ACCC3285A309"
readonly LINUX_ROOT_ARM64_GUID="B921B045-1DF0-41C3-AF44-4C6F280D3FAE"
readonly DEPTHCHARGE_TROGDOR_MAX_BYTES=$((512 * 1024 * 1024))

# Locate vboot developer keys across standard Arch Linux / Arch Linux ARM / Debian paths.
find_vboot_devkeys_dir() {
  local candidate
  for candidate in \
    "${VBOOT_DEVKEYS_DIR:-}" \
    /usr/share/vboot/devkeys \
    /usr/share/vboot/testkeys \
    /etc/vboot/devkeys; do
    if [[ -n $candidate && -f "$candidate/kernel.keyblock" && -f "$candidate/kernel_data_key.vbprivk" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

# Compress an uncompressed ARM64 kernel Image for Depthcharge FIT.
# Usage: compress_depthcharge_kernel <input_image> <output_file> <lz4|lzma|none>
compress_depthcharge_kernel() {
  local input=$1 output=$2 comp=$3
  case "$comp" in
    lz4)
      # Depthcharge FIT CompressionLz4 calls ulz4fn() which expects standard LZ4 frame format (magic 0x184D2204, NOT legacy -l).
      lz4 -z -9 -f "$input" "$output" >/dev/null 2>&1
      ;;
    lzma)
      lzma -9 -c "$input" >"$output"
      ;;
    none)
      cp -f -- "$input" "$output"
      ;;
    *)
      die "Unsupported Depthcharge kernel compression: $comp (expected lz4, lzma, or none)"
      ;;
  esac
}

# Generate a deterministic FIT .its source file for SC7180 LAZOR with uncompressed
# multi-DTB entries and optional initramfs.
# Usage: generate_lazor_its <output_its> <kernel_bin> <kernel_comp> <initramfs_or_empty> <dtb1> [dtb2...]
generate_lazor_its() {
  local out_its=$1 kernel_bin=$2 kernel_comp=$3 initramfs=$4
  shift 4
  local dtbs=("$@")

  (( ${#dtbs[@]} > 0 )) || die "generate_lazor_its requires at least one .dtb file"

  local idx=1 dtb base compat_raw compat_list
  {
    cat <<EOF
/dts-v1/;

/ {
    description = "Omarchy Linux for Acer Chromebook Spin 513 (LAZOR / SC7180)";
    #address-cells = <1>;

    images {
        kernel-1 {
            description = "linux-omarchy arm64 kernel";
            data = /incbin/("${kernel_bin}");
            type = "kernel_noload";
            arch = "arm64";
            os = "linux";
            compression = "${kernel_comp}";
            load = <0>;
            entry = <0>;
        };
EOF

    if [[ -n $initramfs ]]; then
      cat <<EOF

        ramdisk-1 {
            description = "Omarchy initramfs";
            data = /incbin/("${initramfs}");
            type = "ramdisk";
            arch = "arm64";
            os = "linux";
            compression = "none";
        };
EOF
    fi

    for dtb in "${dtbs[@]}"; do
      base=$(basename "$dtb" .dtb)
      cat <<EOF

        fdt-${idx} {
            description = "${base}";
            data = /incbin/("${dtb}");
            type = "flat_dt";
            arch = "arm64";
            compression = "none";
            hash-1 {
                algo = "sha1";
            };
        };
EOF
      idx=$((idx + 1))
    done

    printf '    };\n\n    configurations {\n'
    idx=1
    for dtb in "${dtbs[@]}"; do
      base=$(basename "$dtb" .dtb)
      # Extract root compatible strings from the DTB so Depthcharge can match
      # the exact LAZOR board revision & SKU (e.g. google,lazor-rev9-sku0).
      compat_raw=$(fdtget -t s "$dtb" / compatible 2>/dev/null || true)
      compat_list=""
      if [[ -n $compat_raw ]]; then
        local token
        for token in $compat_raw; do
          compat_list+="${compat_list:+, }\"${token}\""
        done
      fi

      cat <<EOF
        conf-${idx} {
            description = "${base}";
EOF
      if [[ -n $compat_list ]]; then
        printf '            compatible = %s;\n' "$compat_list"
      fi
      printf '            kernel = "kernel-1";\n'
      printf '            fdt = "fdt-%d";\n' "$idx"
      if [[ -n $initramfs ]]; then
        printf '            ramdisk = "ramdisk-1";\n'
      fi
      printf '        };\n'
      idx=$((idx + 1))
    done

    printf '    };\n};\n'
  } >"$out_its"
}

# Pack, sign, and verify a complete Depthcharge .kpart image for LAZOR.
# Usage:
#   build_depthcharge_kpart \
#     --kernel <raw_arm64_Image> \
#     --initramfs <initramfs.img> \
#     --cmdline <cmdline_string> \
#     --output <out.kpart> \
#     [--compression <lz4|lzma|none>] \
#     [--keydir <vboot_devkeys_dir>] \
#     [--max-bytes <limit>] \
#     -- <dtb1> [dtb2...]
build_depthcharge_kpart() {
  local kernel="" initramfs="" cmdline="" output="" comp="lz4" keydir="" max_bytes=$DEPTHCHARGE_TROGDOR_MAX_BYTES
  local dtbs=()

  while (( $# > 0 )); do
    case "$1" in
      --kernel)      kernel=$2; shift 2 ;;
      --initramfs)   initramfs=$2; shift 2 ;;
      --cmdline)     cmdline=$2; shift 2 ;;
      --output)      output=$2; shift 2 ;;
      --compression) comp=$2; shift 2 ;;
      --keydir)      keydir=$2; shift 2 ;;
      --max-bytes)   max_bytes=$2; shift 2 ;;
      --)            shift; dtbs=("$@"); break ;;
      *)             die "build_depthcharge_kpart: unknown option $1" ;;
    esac
  done

  [[ -f $kernel ]]  || die "Kernel image not found: $kernel"
  [[ -n $output ]]  || die "Output path (--output) is required"
  [[ -n $cmdline ]] || die "Kernel cmdline (--cmdline) is required"
  (( ${#dtbs[@]} > 0 )) || die "At least one LAZOR .dtb is required"

  if [[ -n $initramfs && ! -f $initramfs ]]; then
    die "Initramfs not found: $initramfs"
  fi

  is_raw_arm64_kernel_image "$kernel" || die "Kernel '$kernel' is not an uncompressed ARM64 Image (missing ARMd magic at offset 56)"

  if [[ -z $keydir ]]; then
    keydir=$(find_vboot_devkeys_dir) || die "Could not find vboot devkeys (install vboot-utils or set VBOOT_DEVKEYS_DIR)"
  fi

  local vbutil_cmd=()
  if command -v vbutil_kernel >/dev/null 2>&1; then
    vbutil_cmd=(vbutil_kernel)
  elif command -v futility >/dev/null 2>&1; then
    vbutil_cmd=(futility vbutil_kernel)
  else
    die "Neither vbutil_kernel nor futility is installed (install vboot-utils)"
  fi
  require_cmds mkimage dtc fdtget
  [[ $comp == "lz4" ]]  && require_cmds lz4
  [[ $comp == "lzma" ]] && require_cmds lzma

  local workdir
  workdir=$(mktemp -d "${TMPDIR:-/tmp}/depthcharge-fit.XXXXXX")
  trap 'rm -rf -- "${workdir:-}"' RETURN

  local staged_kernel="$workdir/Image.${comp}"
  compress_depthcharge_kernel "$kernel" "$staged_kernel" "$comp"

  local staged_initramfs=""
  if [[ -n $initramfs ]]; then
    staged_initramfs="$workdir/initramfs.img"
    cp -f -- "$initramfs" "$staged_initramfs"
  fi

  local staged_dtbs=() dtb dtb_copy
  for dtb in "${dtbs[@]}"; do
    [[ -f $dtb ]] || die "DTB not found: $dtb"
    dtb_copy="$workdir/$(basename "$dtb")"
    cp -f -- "$dtb" "$dtb_copy"
    staged_dtbs+=("$dtb_copy")
  done

  local its_file="$workdir/kernel.its"
  local fit_file="$workdir/kernel.itb"
  generate_lazor_its "$its_file" "$staged_kernel" "$comp" "$staged_initramfs" "${staged_dtbs[@]}"

  mkimage -D "-I dts -O dtb -p 2048" -f "$its_file" "$fit_file" >/dev/null

  # Prepare cmdline file and empty bootloader stub (required by vbutil_kernel).
  local cmdline_file="$workdir/cmdline"
  local bootloader_file="$workdir/bootloader.bin"
  printf '%s\n' "$cmdline" >"$cmdline_file"
  dd if=/dev/zero of="$bootloader_file" bs=512 count=1 status=none

  local staged_kpart="$workdir/vmlinux.kpart"
  # Note: ChromeOS vboot always uses `--arch arm` for both 32-bit ARM and ARM64.
  "${vbutil_cmd[@]}" \
    --pack "$staged_kpart" \
    --keyblock "$keydir/kernel.keyblock" \
    --signprivate "$keydir/kernel_data_key.vbprivk" \
    --version 1 \
    --config "$cmdline_file" \
    --bootloader "$bootloader_file" \
    --vmlinuz "$fit_file" \
    --arch arm >/dev/null

  # Verify signature before accepting the image.
  if [[ -f "$keydir/kernel_subkey.vbpubk" ]]; then
    "${vbutil_cmd[@]}" --verify "$staged_kpart" --signpubkey "$keydir/kernel_subkey.vbpubk" >/dev/null
  else
    "${vbutil_cmd[@]}" --verify "$staged_kpart" >/dev/null
  fi

  local kpart_size
  kpart_size=$(stat -c '%s' "$staged_kpart")
  if (( kpart_size > DEPTHCHARGE_TROGDOR_MAX_BYTES )); then
    die "Built kpart ($kpart_size bytes) exceeds Trogdor Depthcharge 512 MiB limit"
  fi
  if (( kpart_size > max_bytes )); then
    die "Built kpart ($(format_mib "$kpart_size")) exceeds target partition limit ($(format_mib "$max_bytes"))"
  fi

  mkdir -p "$(dirname "$output")"
  cp -f -- "$staged_kpart" "$output"
  chmod 0644 "$output"
}

# Create a Depthcharge-compatible GPT layout on a target disk or loop device:
#   Partition 1: KERN-A (ChromeOS Kernel GUID, size MiB, default 128 MiB)
#   Partition 2: KERN-B (ChromeOS Kernel GUID, size MiB, default 128 MiB)
#   Partition 3: OMARCHY-ROOT (Linux ARM64 root GUID, remaining space)
# Usage: create_depthcharge_gpt <disk> [kern_mib] [root_label] [single_kern_slot:0|1]
create_depthcharge_gpt() {
  local disk=$1
  local kern_mib=${2:-128}
  local root_label=${3:-OMARCHY-LUKS}
  local single_kern=${4:-0}

  require_cmds cgpt

  local sectors sector_size kern_sectors start_sector end_sector
  sector_size=$(blockdev --getss "$disk" 2>/dev/null || echo 512)
  sectors=$(blockdev --getsz "$disk")
  # blockdev --getsz always reports 512-byte sectors; convert if sector_size != 512.
  if (( sector_size != 512 )); then
    sectors=$(( (sectors * 512) / sector_size ))
  fi
  kern_sectors=$(( (kern_mib * 1024 * 1024) / sector_size ))
  # Align start to 1 MiB (2048 512-byte sectors) and leave 1 MiB at end for backup GPT.
  local align=$(( (1024 * 1024) / sector_size ))
  local usable_end=$(( sectors - align ))

  cgpt create -z "$disk"
  cgpt create "$disk"

  start_sector=$align
  cgpt add -i 1 -t kernel -b "$start_sector" -s "$kern_sectors" -l KERN-A -P 10 -T 5 -S 1 "$disk"
  start_sector=$(( start_sector + kern_sectors ))

  if (( single_kern == 0 )); then
    cgpt add -i 2 -t kernel -b "$start_sector" -s "$kern_sectors" -l KERN-B -P 5 -T 5 -S 1 "$disk"
    start_sector=$(( start_sector + kern_sectors ))
    local root_idx=3
  else
    local root_idx=2
  fi

  end_sector=$(( usable_end - start_sector ))
  (( end_sector > align * 64 )) || die "Disk $disk is too small after reserving kernel partition(s)"

  cgpt add -i "$root_idx" -t "$LINUX_ROOT_ARM64_GUID" -b "$start_sector" -s "$end_sector" -l "$root_label" "$disk"
  cgpt boot -p "$disk" >/dev/null 2>&1 || true
}
