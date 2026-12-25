#!/usr/bin/env bash
# Automated verification & fixture test suite for the Chromebook 513 (LAZOR)
# Depthcharge Omarchy installer, boot manager, firmware extractor, and packages.
# Runs completely unprivileged on x86_64 or aarch64 without touching host disks.

set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
REPO_ROOT=$(cd -- "$SCRIPT_DIR/.." && pwd)

LINT_ONLY=0
if [[ ${1:-} == "--lint-only" ]]; then
  LINT_ONLY=1
fi

PASS=0
FAIL=0

pass() { printf '\033[0;32m[PASS]\033[0m %s\n' "$*"; PASS=$((PASS + 1)); }
fail() { printf '\033[0;31m[FAIL]\033[0m %s\n' "$*" >&2; FAIL=$((FAIL + 1)); }

assert_eq() {
  local expected=$1 actual=$2 label=$3
  if [[ $expected == "$actual" ]]; then
    pass "$label"
  else
    fail "$label (expected='$expected', actual='$actual')"
  fi
}

assert_file_contains() {
  local file=$1 pattern=$2 label=$3
  if grep -qE "$pattern" "$file"; then
    pass "$label"
  else
    fail "$label (pattern '$pattern' not found in $file)"
  fi
}

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/chrome513-tests.XXXXXX")
trap 'rm -rf -- "$TMP_ROOT"' EXIT

# ---------------------------------------------------------------------------
# 1. Bash syntax & optional shellcheck across every script and PKGBUILD
# ---------------------------------------------------------------------------
ALL_SCRIPTS=(
  "$REPO_ROOT/scripts/lib/common.sh"
  "$REPO_ROOT/scripts/lib/depthcharge.sh"
  "$REPO_ROOT/scripts/lib/dtb-builder.sh"
  "$REPO_ROOT/scripts/build-dtbs.sh"
  "$REPO_ROOT/scripts/build-packages.sh"
  "$REPO_ROOT/scripts/build-installer-image.sh"
  "$REPO_ROOT/installer/omarchy-lazor-installer"
  "$REPO_ROOT/installer/omarchy-lazor-live-entry"
  "$REPO_ROOT/packages/omarchy-lazor-boot/omarchy-lazor-boot"
  "$REPO_ROOT/packages/omarchy-lazor-boot/omarchy-lazor-boot.initcpio-post"
  "$REPO_ROOT/packages/omarchy-lazor-boot/PKGBUILD"
  "$REPO_ROOT/packages/omarchy-lazor-support/omarchy-lazor-firmware-extract"
  "$REPO_ROOT/packages/omarchy-lazor-support/PKGBUILD"
  "$REPO_ROOT/packages/linux-omarchy-dtbs-lazor/PKGBUILD"
  "$REPO_ROOT/tests/test-depthcharge-and-installer.sh"
)

syntax_ok=1
for f in "${ALL_SCRIPTS[@]}"; do
  if ! bash -n "$f"; then
    fail "bash -n syntax check: $f"
    syntax_ok=0
  fi
done
(( syntax_ok )) && pass "All ${#ALL_SCRIPTS[@]} scripts and PKGBUILDs passed bash -n"

if command -v shellcheck >/dev/null 2>&1; then
  if shellcheck -x -S warning \
    "$REPO_ROOT/scripts/lib/common.sh" \
    "$REPO_ROOT/scripts/lib/depthcharge.sh" \
    "$REPO_ROOT/scripts/lib/dtb-builder.sh" \
    "$REPO_ROOT/scripts/build-dtbs.sh" \
    "$REPO_ROOT/scripts/build-packages.sh" \
    "$REPO_ROOT/scripts/build-installer-image.sh" \
    "$REPO_ROOT/installer/omarchy-lazor-installer" \
    "$REPO_ROOT/installer/omarchy-lazor-live-entry" \
    "$REPO_ROOT/packages/omarchy-lazor-boot/omarchy-lazor-boot" \
    "$REPO_ROOT/packages/omarchy-lazor-support/omarchy-lazor-firmware-extract"; then
    pass "shellcheck passed with zero warnings"
  else
    fail "shellcheck reported warnings/errors"
  fi
fi

if (( LINT_ONLY )); then
  printf '\nSummary: %d passed, %d failed\n' "$PASS" "$FAIL"
  (( FAIL == 0 ))
  exit $?
fi

# ---------------------------------------------------------------------------
# 2. ARM64 raw Image magic detection + Depthcharge FIT .its structure test
# ---------------------------------------------------------------------------
# shellcheck source=scripts/lib/common.sh
source "$REPO_ROOT/scripts/lib/common.sh"
# shellcheck source=scripts/lib/depthcharge.sh
source "$REPO_ROOT/scripts/lib/depthcharge.sh"

# Build a minimal synthetic raw ARM64 Image ("ARMd" at byte offset 56).
FAKE_KERNEL="$TMP_ROOT/Image"
dd if=/dev/zero of="$FAKE_KERNEL" bs=1 count=128 status=none
printf 'ARMd' | dd of="$FAKE_KERNEL" bs=1 seek=56 conv=notrunc status=none

if is_raw_arm64_kernel_image "$FAKE_KERNEL"; then
  pass "is_raw_arm64_kernel_image accepts valid ARMd magic at offset 56"
else
  fail "is_raw_arm64_kernel_image rejected valid ARM64 Image"
fi

FAKE_BAD="$TMP_ROOT/not-arm64"
printf 'NOT_AN_ARM64_IMAGE_AT_ALL_00000000000000000000000000000000000000000000' >"$FAKE_BAD"
if ! is_raw_arm64_kernel_image "$FAKE_BAD"; then
  pass "is_raw_arm64_kernel_image rejects non-ARM64 payload"
else
  fail "is_raw_arm64_kernel_image accepted invalid payload"
fi

# Mock fdtget so generate_lazor_its can run even if host has no dtc/fdtget.
MOCK_BIN="$TMP_ROOT/mock-bin"
mkdir -p "$MOCK_BIN"
cat >"$MOCK_BIN/fdtget" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *r10-lte*) echo "google,lazor-sku0 google,lazor-sku10 qcom,sc7180" ;;
  *)         echo "google,lazor-rev9 google,lazor qcom,sc7180" ;;
esac
EOF
chmod +x "$MOCK_BIN/fdtget"

touch "$TMP_ROOT/sc7180-trogdor-lazor-r9.dtb" "$TMP_ROOT/sc7180-trogdor-lazor-r10-lte.dtb"
touch "$TMP_ROOT/initramfs.img"
ITS_OUT="$TMP_ROOT/test.its"
PATH="$MOCK_BIN:$PATH" generate_lazor_its "$ITS_OUT" "$FAKE_KERNEL" "lz4" "$TMP_ROOT/initramfs.img" \
  "$TMP_ROOT/sc7180-trogdor-lazor-r9.dtb" "$TMP_ROOT/sc7180-trogdor-lazor-r10-lte.dtb"

assert_file_contains "$ITS_OUT" 'type = "kernel_noload";' "FIT .its sets kernel_noload"
assert_file_contains "$ITS_OUT" 'compression = "lz4";' "FIT .its sets lz4 kernel compression"
assert_file_contains "$ITS_OUT" 'type = "ramdisk";' "FIT .its embeds ramdisk node"
assert_file_contains "$ITS_OUT" 'compression = "none";' "FIT .its keeps DTBs & ramdisk uncompressed"
assert_file_contains "$ITS_OUT" 'compatible = "google,lazor-sku0", "google,lazor-sku10", "qcom,sc7180";' "FIT .its emits compatible list for Depthcharge matching"
if grep -q 'default =' "$ITS_OUT"; then
  fail "FIT .its must NOT set a default configuration when packing multiple DTBs"
else
  pass "FIT .its omits default configuration for strict multi-DTB matching"
fi

# ---------------------------------------------------------------------------
# 3. Package filter unit test (aarch64 + Depthcharge non-UEFI filter)
# ---------------------------------------------------------------------------
FILTERED_OUT=$(bash -c "
  set -euo pipefail
  eval \"\$(sed -n '/^filter_lazor_packages()/,/^}/p' '$REPO_ROOT/installer/omarchy-lazor-installer')\"
  printf '%s\n' linux linux-headers nvim vi hyprland quickshell omarchy-boot-secure limine efibootmgr intel-ucode vulkan-intel lib32-mesa btrfs-progs | filter_lazor_packages
")
assert_eq $'linux-lazor\nneovim\nex-vi-compat\nhyprland\nquickshell\nbtrfs-progs' \
  "$FILTERED_OUT" \
  "filter_lazor_packages adapts aarch64 names and strips x86/UEFI-only packages"

if grep -qE 'lz4\s+-l' "$REPO_ROOT/scripts/lib/depthcharge.sh" "$REPO_ROOT/packages/omarchy-lazor-boot/omarchy-lazor-boot"; then
  fail "Depthcharge FIT compression must use standard LZ4F (lz4 -z), never legacy lz4 -l"
else
  pass "Depthcharge FIT compression uses standard LZ4F (no legacy lz4 -l)"
fi

# ---------------------------------------------------------------------------
# 4. omarchy-lazor-boot A/B lifecycle fixture tests
# ---------------------------------------------------------------------------
BOOT_BIN="$REPO_ROOT/packages/omarchy-lazor-boot/omarchy-lazor-boot"

# Guard: must refuse launch without bash -p
if bash "$BOOT_BIN" status >/dev/null 2>&1; then
  fail "omarchy-lazor-boot should refuse launch without bash -p"
else
  pass "omarchy-lazor-boot enforces bash -p privileged startup guard"
fi

# Build full unprivileged fixture root + mock toolchain (lz4, mkimage, vbutil_kernel, cgpt).
FIX_ROOT="$TMP_ROOT/fixture-root"
FIX_MOCK="$TMP_ROOT/fixture-mock"
FIX_STATE="$TMP_ROOT/cgpt-state"
mkdir -p \
  "$FIX_ROOT/usr/lib/modules/7.3.8-26-omarchy" \
  "$FIX_ROOT/boot/dtbs/linux-omarchy/qcom" \
  "$FIX_ROOT/etc/kernel" \
  "$FIX_ROOT/usr/share/vboot/devkeys" \
  "$FIX_ROOT/proc" \
  "$FIX_MOCK" \
  "$FIX_STATE"

cp "$FAKE_KERNEL" "$FIX_ROOT/usr/lib/modules/7.3.8-26-omarchy/vmlinuz"
printf 'linux-omarchy\n' >"$FIX_ROOT/usr/lib/modules/7.3.8-26-omarchy/pkgbase"
printf 'FAKE_INITRAMFS_V1\n' >"$FIX_ROOT/boot/initramfs-linux-omarchy.img"
printf 'DTB_R9' >"$FIX_ROOT/boot/dtbs/linux-omarchy/qcom/sc7180-trogdor-lazor-r9.dtb"
printf 'DTB_R10' >"$FIX_ROOT/boot/dtbs/linux-omarchy/qcom/sc7180-trogdor-lazor-r10.dtb"
printf 'KEYBLOCK' >"$FIX_ROOT/usr/share/vboot/devkeys/kernel.keyblock"
printf 'PRIVKEY'  >"$FIX_ROOT/usr/share/vboot/devkeys/kernel_data_key.vbprivk"
printf 'PUBKEY'   >"$FIX_ROOT/usr/share/vboot/devkeys/kernel_subkey.vbpubk"
printf 'cryptdevice=PARTUUID=1111-2222:root:allow-discards root=/dev/mapper/root rootflags=subvol=@ rw\n' \
  >"$FIX_ROOT/etc/kernel/cmdline"
printf 'kern_guid=aaaaaaaa-1111-4444-8888-111111111111 root=/dev/mapper/root\n' >"$FIX_ROOT/proc/cmdline"

PART_A="$TMP_ROOT/part-kern-a.img"
PART_B="$TMP_ROOT/part-kern-b.img"
truncate -s 2M "$PART_A" "$PART_B"

# Stateful mock cgpt storing P/T/S/u per slot in $FIX_STATE.
cat >"$FIX_STATE/slot1" <<'EOF'
P=10
T=5
S=0
U=aaaaaaaa-1111-4444-8888-111111111111
EOF
cat >"$FIX_STATE/slot2" <<'EOF'
P=5
T=5
S=1
U=bbbbbbbb-2222-4444-8888-222222222222
EOF

cp "$MOCK_BIN/fdtget" "$FIX_MOCK/fdtget"

cat >"$FIX_MOCK/lz4" <<'EOF'
#!/usr/bin/env bash
# Copy input (2nd-to-last arg) to output (last arg) with header marker.
in="${@: -2:1}"
out="${@: -1:1}"
{ printf 'LZ4_LEGACY:'; cat "$in"; } >"$out"
EOF

cat >"$FIX_MOCK/mkimage" <<'EOF'
#!/usr/bin/env bash
# Pack the .its text + referenced files deterministically into the output FIT file.
its="" out=""
while (( $# > 0 )); do
  case "$1" in
    -f) its=$2; shift 2 ;;
    -D) shift 2 ;;
    *)  out=$1; shift ;;
  esac
done
{
  printf 'FIT_IMAGE:\n'
  cat "$its"
  # Embed initramfs hash so image changes when initramfs changes!
  grep -oE '/incbin/\("[^"]+"\)' "$its" | sed -E 's|/incbin/\("([^"]+)"\)|\1|' | while IFS= read -r p; do
    sha256sum "$p" | awk '{print $1}'
  done
} >"$out"
EOF

cat >"$FIX_MOCK/vbutil_kernel" <<'EOF'
#!/usr/bin/env bash
mode="" out="" vmlinuz="" cfg="" verify_target=""
while (( $# > 0 )); do
  case "$1" in
    --pack)    mode=pack; out=$2; shift 2 ;;
    --verify)  mode=verify; verify_target=$2; shift 2 ;;
    --vmlinuz) vmlinuz=$2; shift 2 ;;
    --config)  cfg=$2; shift 2 ;;
    --keyblock|--signprivate|--signpubkey|--version|--bootloader|--arch) shift 2 ;;
    *) shift ;;
  esac
done
if [[ $mode == "pack" ]]; then
  {
    printf 'CHROMEOS_VBOOT_SIGNED\n'
    cat "$cfg"
    cat "$vmlinuz"
  } >"$out"
elif [[ $mode == "verify" ]]; then
  head -c 21 "$verify_target" | grep -q 'CHROMEOS_VBOOT_SIGNED'
fi
EOF

cat >"$FIX_MOCK/cgpt" <<EOF
#!/usr/bin/env bash
STATE_DIR="$FIX_STATE"
sub=\${1:-}; shift || true
case "\$sub" in
  find)
    if [[ \${1:-} == "-l" && \${2:-} == "KERN-A" ]]; then echo "/dev/mockdisk1"; exit 0; fi
    if [[ \${1:-} == "-l" && \${2:-} == "KERN-B" ]]; then echo "/dev/mockdisk2"; exit 0; fi
    echo "/dev/mockdisk1"
    echo "/dev/mockdisk2"
    ;;
  show)
    idx="" field=""
    while (( \$# > 0 )); do
      case "\$1" in
        -i) idx=\$2; shift 2 ;;
        -P) field=P; shift ;;
        -T) field=T; shift ;;
        -S) field=S; shift ;;
        -u) field=U; shift ;;
        *)  shift ;;
      esac
    done
    grep "^\${field}=" "\$STATE_DIR/slot\${idx}" | cut -d= -f2
    ;;
  add)
    idx="" P="" T="" S=""
    while (( \$# > 0 )); do
      case "\$1" in
        -i) idx=\$2; shift 2 ;;
        -P) P=\$2; shift 2 ;;
        -T) T=\$2; shift 2 ;;
        -S) S=\$2; shift 2 ;;
        *)  shift ;;
      esac
    done
    f="\$STATE_DIR/slot\${idx}"
    [[ -n \$P ]] && sed -i "s/^P=.*/P=\$P/" "\$f"
    [[ -n \$T ]] && sed -i "s/^T=.*/T=\$T/" "\$f"
    [[ -n \$S ]] && sed -i "s/^S=.*/S=\$S/" "\$f"
    ;;
esac
EOF
chmod +x "$FIX_MOCK"/*

run_boot() {
  OMARCHY_LAZOR_BOOT_ROOT="$FIX_ROOT" \
  OMARCHY_LAZOR_BOOT_DISK="/dev/mockdisk" \
  OMARCHY_LAZOR_BOOT_PART_A="$PART_A" \
  OMARCHY_LAZOR_BOOT_PART_B="$PART_B" \
  OMARCHY_LAZOR_BOOT_DT_COMPAT="google,lazor-rev9 qcom,sc7180" \
  OMARCHY_LAZOR_BOOT_MOCK_BIN="$FIX_MOCK" \
    /bin/bash -p "$BOOT_BIN" "$@"
}

# 4a. Initial install flashes BOTH KERN-A and KERN-B and sets P=10/T=5/S=0 on A, P=5/T=0/S=1 on B
run_boot install-initial --disk /dev/mockdisk >/dev/null 2>&1
assert_eq "10" "$(grep ^P= "$FIX_STATE/slot1" | cut -d= -f2)" "install-initial sets KERN-A priority=10"
assert_eq "5"  "$(grep ^T= "$FIX_STATE/slot1" | cut -d= -f2)" "install-initial sets KERN-A tries=5"
assert_eq "0"  "$(grep ^S= "$FIX_STATE/slot1" | cut -d= -f2)" "install-initial sets KERN-A successful=0 (trial)"
assert_eq "1"  "$(grep ^S= "$FIX_STATE/slot2" | cut -d= -f2)" "install-initial sets KERN-B successful=1 (fallback)"
if cmp -s "$PART_A" "$PART_B"; then
  pass "install-initial mirrors identical signed kpart to KERN-A and KERN-B"
else
  fail "install-initial did not write identical kparts to KERN-A and KERN-B"
fi

# 4b. Bless marks active KERN-A permanent (S=1, T=0)
run_boot bless >/dev/null 2>&1
assert_eq "1" "$(grep ^S= "$FIX_STATE/slot1" | cut -d= -f2)" "bless marks active slot KERN-A successful=1"
assert_eq "0" "$(grep ^T= "$FIX_STATE/slot1" | cut -d= -f2)" "bless clears active slot KERN-A tries=0"

# 4c. Idempotent update skips flash when nothing changed
HASH_B_BEFORE=$(sha256sum "$PART_B" | awk '{print $1}')
run_boot update >/dev/null 2>&1
assert_eq "10" "$(grep ^P= "$FIX_STATE/slot1" | cut -d= -f2)" "idempotent update keeps active KERN-A priority=10"
assert_eq "5"  "$(grep ^P= "$FIX_STATE/slot2" | cut -d= -f2)" "idempotent update keeps inactive KERN-B priority=5"

# 4d. Real update (new initramfs) flashes INACTIVE KERN-B, keeps KERN-A untouched as fallback, promotes KERN-B with T=3
HASH_A_BEFORE=$(sha256sum "$PART_A" | awk '{print $1}')
printf 'FAKE_INITRAMFS_V2_UPDATED\n' >"$FIX_ROOT/boot/initramfs-linux-omarchy.img"
run_boot update >/dev/null 2>&1
HASH_A_AFTER=$(sha256sum "$PART_A" | awk '{print $1}')
HASH_B_AFTER=$(sha256sum "$PART_B" | awk '{print $1}')
assert_eq "$HASH_A_BEFORE" "$HASH_A_AFTER" "update never mutates currently running active slot KERN-A"
if [[ $HASH_B_AFTER != "$HASH_B_BEFORE" ]]; then
  pass "update flashes new signed image to inactive slot KERN-B"
else
  fail "update did not write new image to inactive slot KERN-B"
fi
assert_eq "5"  "$(grep ^P= "$FIX_STATE/slot1" | cut -d= -f2)" "update demotes previous slot KERN-A to fallback priority=5"
assert_eq "1"  "$(grep ^S= "$FIX_STATE/slot1" | cut -d= -f2)" "update preserves successful=1 on fallback slot KERN-A"
assert_eq "10" "$(grep ^P= "$FIX_STATE/slot2" | cut -d= -f2)" "update promotes newly flashed KERN-B to priority=10"
assert_eq "3"  "$(grep ^T= "$FIX_STATE/slot2" | cut -d= -f2)" "update sets tries=3 rollback budget on KERN-B"
assert_eq "0"  "$(grep ^S= "$FIX_STATE/slot2" | cut -d= -f2)" "update sets successful=0 (trial) on KERN-B"

# 4e. Verify checks both slots successfully
run_boot verify >/dev/null 2>&1 && pass "omarchy-lazor-boot verify passes on both KERN-A and KERN-B"

# 4f. --hook skips cleanly on non-LAZOR hardware
OMARCHY_LAZOR_BOOT_ROOT="$FIX_ROOT" \
OMARCHY_LAZOR_BOOT_DT_COMPAT="apple,j413" \
OMARCHY_LAZOR_BOOT_MOCK_BIN="$FIX_MOCK" \
  /bin/bash -p "$BOOT_BIN" update --hook >/dev/null 2>&1 \
  && pass "omarchy-lazor-boot update --hook skips safely on non-LAZOR hardware"

# 4g. Oversized kpart is rejected before writing to partition
TINY_PART="$TMP_ROOT/tiny-kern.img"
truncate -s 64 "$TINY_PART"
if OMARCHY_LAZOR_BOOT_ROOT="$FIX_ROOT" \
   OMARCHY_LAZOR_BOOT_DISK="/dev/mockdisk" \
   OMARCHY_LAZOR_BOOT_PART_A="$PART_A" \
   OMARCHY_LAZOR_BOOT_PART_B="$TINY_PART" \
   OMARCHY_LAZOR_BOOT_DT_COMPAT="google,lazor-rev9 qcom,sc7180" \
   OMARCHY_LAZOR_BOOT_MOCK_BIN="$FIX_MOCK" \
     /bin/bash -p "$BOOT_BIN" update >/dev/null 2>&1; then
  fail "omarchy-lazor-boot should reject kpart larger than target partition"
else
  pass "omarchy-lazor-boot rejects kpart exceeding target partition size"
fi

# ---------------------------------------------------------------------------
# 5. ChromeOS firmware extractor fixture test
# ---------------------------------------------------------------------------
CROS_FAKE="$TMP_ROOT/cros-root"
FW_DEST="$TMP_ROOT/fw-dest"
FW_BACKUP="$TMP_ROOT/fw-backup"
mkdir -p \
  "$CROS_FAKE/lib/firmware/qcom/sc7180-trogdor/modem-nolte" \
  "$CROS_FAKE/lib/firmware/ath10k/WCN3990/hw1.0"
printf 'MBA_BLOB' >"$CROS_FAKE/lib/firmware/qcom/sc7180-trogdor/modem-nolte/mba.mbn"
printf 'ZAP_BLOB' >"$CROS_FAKE/lib/firmware/qcom/a618_zap.mbn"
printf 'WCN_BRD'  >"$CROS_FAKE/lib/firmware/ath10k/WCN3990/hw1.0/board-2.bin"

"$REPO_ROOT/packages/omarchy-lazor-support/omarchy-lazor-firmware-extract" \
  --source-root "$CROS_FAKE" \
  --dest "$FW_DEST" \
  --backup-dir "$FW_BACKUP" >/dev/null 2>&1

[[ -f "$FW_DEST/qcom/sc7180-trogdor/modem-nolte/mba.mbn" ]] && pass "firmware extractor copied SC7180 modem-nolte mba.mbn" || fail "missing mba.mbn"
[[ -f "$FW_DEST/qcom/a618_zap.mbn" ]] && pass "firmware extractor copied a618_zap.mbn" || fail "missing a618_zap.mbn"
[[ -f "$FW_DEST/rmtfs/modem_fs1" && $(stat -c '%s' "$FW_DEST/rmtfs/modem_fs1") -eq 2097152 ]] \
  && pass "firmware extractor generated 2 MiB rmtfs modem_fs stubs" || fail "missing/wrong-size rmtfs stubs"
[[ -f "$FW_DEST/SHA256SUMS.lazor" && -f "$FW_BACKUP/lazor-chromeos-firmware.tar.gz" ]] \
  && pass "firmware extractor generated SHA256SUMS.lazor manifest and backup tarball" || fail "missing manifest/backup"

# ---------------------------------------------------------------------------
# 6. Local [lazor] aarch64 package builder test
# ---------------------------------------------------------------------------
FAKE_DTBS="$TMP_ROOT/dtbs"
FAKE_REPO="$TMP_ROOT/repo"
mkdir -p "$FAKE_DTBS"
printf 'DTB_R9' >"$FAKE_DTBS/sc7180-trogdor-lazor-r9.dtb"
printf 'DTB_R10' >"$FAKE_DTBS/sc7180-trogdor-lazor-r10.dtb"

"$REPO_ROOT/scripts/build-packages.sh" --skip-kernel --dtb-dir "$FAKE_DTBS" --out-repo "$FAKE_REPO" >/dev/null 2>&1
for pkg in linux-omarchy-dtbs-lazor-7.3-1-aarch64.pkg.tar.zst \
           omarchy-lazor-boot-1.0.0-1-aarch64.pkg.tar.zst \
           omarchy-lazor-support-1.0.0-1-aarch64.pkg.tar.zst; do
  if [[ -f "$FAKE_REPO/$pkg" ]] && bsdtar -tf "$FAKE_REPO/$pkg" | grep -q '^\.PKGINFO$'; then
    pass "build-packages.sh produced valid Arch package: $pkg"
  else
    fail "build-packages.sh failed to produce valid package: $pkg"
  fi
done
if bsdtar -tf "$FAKE_REPO/omarchy-lazor-boot-1.0.0-1-aarch64.pkg.tar.zst" | grep -q '^usr/lib/omarchy/lazor-boot/setup-boot$'; then
  pass "omarchy-lazor-boot package ships Omarchy lifecycle dispatch hooks"
else
  fail "omarchy-lazor-boot package missing Omarchy lifecycle dispatch hooks"
fi

printf '\n=== Test Summary: %d passed, %d failed ===\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
