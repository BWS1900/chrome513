#!/usr/bin/env bash
# Builds a bootable Depthcharge USB/SD Omarchy Installer disk image (.img) for
# the Acer Chromebook Spin 513 (LAZOR / SC7180).
#
# Runs on an x86_64 Arch/Omarchy Linux host (with qemu-aarch64-static binfmt_misc)
# OR natively on aarch64 Linux, OR inside container/Dockerfile.
#
# Output disk layout (GPT with ChromeOS Depthcharge kernel partition):
#   Part 1: KERN-A       (128 MiB, ChromeOS Kernel GUID, cgpt -P 10 -T 5 -S 1)
#                        Signed FIT image containing:
#                          - linux-omarchy raw arm64 Image (legacy LZ4)
#                          - live USB initramfs (SC7180 display + cros_ec keyboard + USB/eMMC)
#                          - all 12 compiled sc7180-trogdor-lazor*.dtb files
#   Part 2: OMARCHY-LIVE (ext4 rootfs with interactive TUI installer + local [lazor] repo)

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/.." && pwd)

# shellcheck source=scripts/lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

KERNEL_TAG="${KERNEL_TAG:-v7.3}"
IMAGE_SIZE_MIB="${IMAGE_SIZE_MIB:-3584}"
KERN_SLOT_MIB="${KERN_SLOT_MIB:-128}"
OUT_IMG="${OUT_IMG:-$REPO_ROOT/build/omarchy-lazor-installer.img}"
DTB_DIR="${DTB_DIR:-$REPO_ROOT/build/dtbs}"
PKG_REPO_DIR="${PKG_REPO_DIR:-$REPO_ROOT/build/repo}"
SKIP_DTB_BUILD=0

usage() {
  cat <<EOF
Usage: sudo $(basename "$0") [options]

Builds a flashable Depthcharge USB/SD Omarchy installer image (.img) for
Acer Chromebook Spin 513 (LAZOR / SC7180).

Options:
  --output PATH         Output raw disk image path (default: $OUT_IMG)
  --size-mib N          Total disk image size in MiB (default: $IMAGE_SIZE_MIB)
  --kernel-tag TAG      Mainline Linux tag for LAZOR DTBs (default: $KERNEL_TAG)
  --dtb-dir DIR         Pre-compiled LAZOR DTB directory (default: $DTB_DIR)
  --skip-dtb-build      Skip running build-dtbs.sh (use existing --dtb-dir)
  -h, --help            Show this help
EOF
}

while (( $# > 0 )); do
  case "$1" in
    --output)         OUT_IMG=$2; shift 2 ;;
    --size-mib)       IMAGE_SIZE_MIB=$2; shift 2 ;;
    --kernel-tag)     KERNEL_TAG=$2; shift 2 ;;
    --dtb-dir)        DTB_DIR=$2; shift 2 ;;
    --skip-dtb-build) SKIP_DTB_BUILD=1; shift ;;
    -h|--help)        usage; exit 0 ;;
    *)                die "Unknown option: $1" ;;
  esac
done

require_root
require_cmds pacstrap arch-chroot losetup mkfs.ext4 blkid sgdisk truncate bsdtar zstd sha256sum

if [[ $(uname -m) != "aarch64" ]]; then
  if [[ ! -d /proc/sys/fs/binfmt_misc ]] || ! ls /proc/sys/fs/binfmt_misc/* >/dev/null 2>&1; then
    mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true
  fi
  if [[ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 && ! -x /usr/bin/qemu-aarch64-static ]]; then
    die "Building aarch64 image on $(uname -m) requires qemu-aarch64 binfmt_misc (install qemu-user-static-binfmt)"
  fi
fi

LOOP_DEV=""
WORK_MNT=""
TEMP_PACMAN=""

cleanup() {
  set +e
  if [[ -n $WORK_MNT ]]; then
    umount -R "$WORK_MNT" 2>/dev/null || true
    rmdir "$WORK_MNT" 2>/dev/null || true
  fi
  if [[ -n $LOOP_DEV ]]; then
    losetup -d "$LOOP_DEV" 2>/dev/null || true
  fi
  rm -f -- "${TEMP_PACMAN:-}" 2>/dev/null || true
}
trap cleanup EXIT

main() {
  mkdir -p "$(dirname "$OUT_IMG")" "$DTB_DIR" "$PKG_REPO_DIR"

  # Step 1: Compile all 12 sc7180-trogdor-lazor*.dtb files matching linux-omarchy.
  if (( ! SKIP_DTB_BUILD )); then
    log_info "Step 1/6: Compiling SC7180 Trogdor LAZOR DTBs ($KERNEL_TAG)..."
    "$SCRIPT_DIR/build-dtbs.sh" --tag "$KERNEL_TAG" --out-dir "$DTB_DIR"
  fi

  # Step 2: Package local LAZOR aarch64 packages and index local pacman repo.
  log_info "Step 2/6: Building local [lazor] aarch64 packages..."
  "$SCRIPT_DIR/build-packages.sh" --dtb-dir "$DTB_DIR" --out-repo "$PKG_REPO_DIR"

  # Step 3: Allocate sparse disk image and create Depthcharge GPT layout.
  # Note: We use sgdisk on the host to create exact ChromeOS KERN-A (GUID
  # FE3A2A5D-4F32-41A7-B725-ACCC3285A309) + OMARCHY-LIVE partitions, then set
  # exact cgpt Depthcharge boot priority/tries/successful bits using cgpt from
  # inside the bootstrapped aarch64 chroot (so host x86_64 needs no vboot-utils!).
  log_info "Step 3/6: Creating ${IMAGE_SIZE_MIB} MiB GPT disk image at $OUT_IMG..."
  rm -f "$OUT_IMG"
  truncate -s "${IMAGE_SIZE_MIB}M" "$OUT_IMG"

  sgdisk --clear \
    --new="1:2048:+${KERN_SLOT_MIB}M" \
    --typecode="1:FE3A2A5D-4F32-41A7-B725-ACCC3285A309" \
    --change-name="1:KERN-A" \
    --new="2:0:0" \
    --typecode="2:B921B045-1DF0-41C3-AF44-4C6F280D3FAE" \
    --change-name="2:OMARCHY-LIVE" \
    "$OUT_IMG" >/dev/null

  LOOP_DEV=$(losetup --find --show --partscan "$OUT_IMG")
  partx -u "$LOOP_DEV" 2>/dev/null || true
  udevadm settle 2>/dev/null || sleep 1

  local part_kern="${LOOP_DEV}p1"
  local part_root="${LOOP_DEV}p2"
  [[ -b $part_kern && -b $part_root ]] || die "Loop partitions did not appear on $LOOP_DEV (pass -v /dev:/dev if running in a container)"

  mkfs.ext4 -q -F -L OMARCHY-LIVE "$part_root"

  WORK_MNT=$(mktemp -d /tmp/omarchy-lazor-img-mnt.XXXXXX)
  mount "$part_root" "$WORK_MNT"

  # Step 4: Bootstrap aarch64 live installer rootfs using official Omarchy ARM mirrors.
  # Initial x86_64->aarch64 bootstrap uses Optional TrustAll because the x86_64
  # build container does not ship archlinuxarm/omarchy GPG keyrings; we then
  # populate archlinuxarm + omarchy keyrings inside the aarch64 chroot so the
  # resulting live USB and installed system enforce full signature checks.
  log_info "Step 4/6: Bootstrapping aarch64 live installer rootfs..."
  local pkg_cache="$REPO_ROOT/build/pkg-cache"
  mkdir -p "$pkg_cache"
  TEMP_PACMAN=$(mktemp /tmp/omarchy-lazor-pacman.XXXXXX.conf)
  sed -e "s|file:///var/cache/omarchy-lazor/repo|file://$PKG_REPO_DIR|g" \
      -e "s|^SigLevel[[:space:]]*=.*|SigLevel    = Optional TrustAll|g" \
      -e "/^\[options\]/a CacheDir = $pkg_cache/" \
    "$REPO_ROOT/configs/pacman-aarch64-stable.conf" >"$TEMP_PACMAN"

  local live_pkgs=()
  while IFS= read -r line; do
    line=$(printf '%s' "$line" | sed -E 's/#.*//; s/^[[:space:]]+//; s/[[:space:]]+$//')
    [[ -n $line ]] && live_pkgs+=("$line")
  done <"$REPO_ROOT/configs/live-packages.txt"
  live_pkgs+=(omarchy-lazor-support)

  pacstrap -C "$TEMP_PACMAN" "$WORK_MNT" "${live_pkgs[@]}"

  # Initialize and populate trusted pacman keyrings inside the aarch64 live rootfs.
  log_info "Initializing archlinuxarm + omarchy pacman keyrings in live rootfs..."
  arch-chroot "$WORK_MNT" bash -euo pipefail -c '
    pacman-key --init
    pacman-key --populate archlinuxarm omarchy
  ' >/dev/null 2>&1 || log_warn "pacman-key populate returned non-zero; check live keyring"

  # Step 5: Install live installer scripts, configs, local repo, and autologin.
  log_info "Step 5/6: Installing live installer TUI, local [lazor] repo, and live initramfs config..."
  install -Dm755 "$REPO_ROOT/installer/omarchy-lazor-installer"     "$WORK_MNT/usr/bin/omarchy-lazor-installer"
  install -Dm755 "$REPO_ROOT/installer/omarchy-lazor-finalize-boot" "$WORK_MNT/usr/bin/omarchy-lazor-finalize-boot"
  install -Dm755 "$REPO_ROOT/installer/omarchy-lazor-live-entry"    "$WORK_MNT/usr/bin/omarchy-lazor-live-entry"
  install -Dm644 "$REPO_ROOT/installer/live-autologin.conf" \
    "$WORK_MNT/etc/systemd/system/getty@tty1.service.d/autologin.conf"

  install -Dm644 "$REPO_ROOT/scripts/lib/common.sh"      "$WORK_MNT/usr/lib/omarchy-lazor-installer/common.sh"
  install -Dm644 "$REPO_ROOT/scripts/lib/depthcharge.sh" "$WORK_MNT/usr/lib/omarchy-lazor-installer/depthcharge.sh"
  install -Dm644 "$REPO_ROOT/configs/pacman-aarch64-stable.conf" "$WORK_MNT/etc/omarchy-lazor/pacman-aarch64-stable.conf"
  install -Dm644 "$REPO_ROOT/configs/pacman-aarch64-stable.conf" "$WORK_MNT/etc/pacman.conf"
  install -Dm644 "$REPO_ROOT/configs/target-packages.txt"        "$WORK_MNT/etc/omarchy-lazor/target-packages.txt"
  install -Dm644 -t "$WORK_MNT/usr/share/vboot/devkeys" \
    "$REPO_ROOT/packages/omarchy-lazor-boot/devkeys/kernel.keyblock" \
    "$REPO_ROOT/packages/omarchy-lazor-boot/devkeys/kernel_data_key.vbprivk" \
    "$REPO_ROOT/packages/omarchy-lazor-boot/devkeys/kernel_subkey.vbpubk"

  # Stage the local [lazor] repository inside the live USB so target installs
  # pull linux-omarchy-dtbs-lazor, omarchy-lazor-boot, and omarchy-lazor-support offline!
  mkdir -p "$WORK_MNT/var/cache/omarchy-lazor/repo"
  cp -a "$PKG_REPO_DIR"/. "$WORK_MNT/var/cache/omarchy-lazor/repo/"
  if [[ ! -f "$WORK_MNT/var/cache/omarchy-lazor/repo/lazor.db.tar.gz" ]]; then
    arch-chroot "$WORK_MNT" repo-add -q /var/cache/omarchy-lazor/repo/lazor.db.tar.gz \
      /var/cache/omarchy-lazor/repo/*.pkg.tar.zst
  fi

  # Ensure rmtfs 2 MiB stubs exist on the live USB so Wi-Fi (ath10k_snoc) comes up live!
  mkdir -p "$WORK_MNT/usr/lib/firmware/rmtfs"
  local stub
  for stub in modem_fs1 modem_fs2 modem_fsc modem_fsg; do
    [[ -f "$WORK_MNT/usr/lib/firmware/rmtfs/$stub" ]] || truncate -s 2M "$WORK_MNT/usr/lib/firmware/rmtfs/$stub"
  done

  # Configure live hostname, fstab, console font, autostart on tty1, and services.
  printf 'omarchy-lazor-live\n' >"$WORK_MNT/etc/hostname"
  printf 'FONT=ter-v24n\n' >"$WORK_MNT/etc/vconsole.conf"
  cat >"$WORK_MNT/root/.bash_profile" <<'EOF'
if [[ -z ${OMARCHY_LIVE_SHELL:-} && $(tty 2>/dev/null) == "/dev/tty1" && -x /usr/bin/omarchy-lazor-live-entry ]]; then
  exec /usr/bin/omarchy-lazor-live-entry
fi
EOF
  arch-chroot "$WORK_MNT" passwd -d root >/dev/null 2>&1 || true
  arch-chroot "$WORK_MNT" systemctl enable NetworkManager.service rmtfs.service >/dev/null 2>&1 || true

  # Step 6: Build & sign the Depthcharge FIT image INSIDE the aarch64 chroot
  # using linux-lazor (built-in Coreboot FB, DRM_MSM, SN65DSI86/PS8640, panel_edp,
  # cros_ec_keyb, fixed regulators, onboard USB hub, ext4 & eMMC — boots direct to
  # OMARCHY-LIVE with a fast ~19 MiB KERN-A and zero initramfs overhead!).
  log_info "Step 6/6: Packing & signing Depthcharge live FIT image and flashing KERN-A..."
  local root_partuuid
  root_partuuid=$(blkid -s PARTUUID -o value "$part_root")
  [[ -n $root_partuuid ]] || die "Could not determine PARTUUID of live root partition $part_root"

  local live_cmdline="root=PARTUUID=${root_partuuid} rootwait rw clk_ignore_unused pd_ignore_unused deferred_probe_timeout=30 console=tty1 loglevel=7"
  local live_kpart_in_chroot="/var/tmp/live-vmlinux.kpart"
  local kern_bytes
  kern_bytes=$(blockdev --getsize64 "$part_kern")

  arch-chroot "$WORK_MNT" bash -euo pipefail -c "
    source /usr/lib/omarchy-lazor-installer/common.sh
    source /usr/lib/omarchy-lazor-installer/depthcharge.sh
    build_depthcharge_kpart \
      --kernel /boot/vmlinuz-linux-lazor \
      --cmdline \"$live_cmdline\" \
      --output \"$live_kpart_in_chroot\" \
      --compression lz4 \
      --max-bytes \"$kern_bytes\" \
      -- /boot/dtbs/linux-lazor/qcom/sc7180-trogdor-*.dtb
  "

  dd if="$WORK_MNT$live_kpart_in_chroot" of="$part_kern" bs=4M conv=fsync status=none
  local kpart_size
  kpart_size=$(stat -c '%s' "$WORK_MNT$live_kpart_in_chroot")
  cmp -n "$kpart_size" -s "$WORK_MNT$live_kpart_in_chroot" "$part_kern" \
    || die "Readback verification failed for KERN-A on $OUT_IMG"
  rm -f "$WORK_MNT$live_kpart_in_chroot"

  # Set ChromeOS Depthcharge GPT attributes (Priority=10, Tries=5, Successful=1)
  # using cgpt from the chroot on the host loop device (bind-mounted temporarily
  # or run natively if cgpt is installed on the host).
  if command -v cgpt >/dev/null 2>&1; then
    cgpt add -i 1 -P 10 -T 5 -S 1 "$LOOP_DEV"
    cgpt show "$LOOP_DEV" >&2
  else
    # Run the chroot's aarch64 cgpt binary directly against the loop device!
    arch-chroot "$WORK_MNT" cgpt add -i 1 -P 10 -T 5 -S 1 "$LOOP_DEV"
    arch-chroot "$WORK_MNT" cgpt show "$LOOP_DEV" >&2
  fi

  sync
  umount -R "$WORK_MNT"
  rmdir "$WORK_MNT"
  WORK_MNT=""
  losetup -d "$LOOP_DEV"
  LOOP_DEV=""

  (
    cd "$(dirname "$OUT_IMG")"
    sha256sum "$(basename "$OUT_IMG")" >"$(basename "$OUT_IMG").sha256"
  )
  chmod 0644 "$OUT_IMG" "${OUT_IMG}.sha256"
  if [[ -n ${HOST_UID:-} && -n ${HOST_GID:-} ]]; then
    chown -R "${HOST_UID}:${HOST_GID}" "$REPO_ROOT/build" 2>/dev/null || true
  fi

  log_ok "Built bootable Depthcharge installer image: $OUT_IMG"
  log_ok "SHA-256 checksum written to: ${OUT_IMG}.sha256"
  cat <<EOF

Next steps:
  1. Flash to a USB stick or SD card (>= 4 GiB):
       sudo dd if="$OUT_IMG" of=/dev/sdX bs=4M status=progress conv=fsync
  2. On the Chromebook 513 (LAZOR) in Developer Mode, enable USB boot once from crosh shell:
       sudo crossystem dev_boot_usb=1 dev_boot_signed_only=0
  3. Reboot with the USB/SD inserted and press Ctrl+U at the Developer Mode screen!
EOF
}

main "$@"
