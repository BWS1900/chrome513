<img src="assets/icon.svg" width="64" height="64" alt="">

# Omarchy Depthcharge Installer for Acer Chromebook Spin 513 (LAZOR)

A hardware-verified, Depthcharge-compatible **Full Omarchy (`stable` `aarch64`)** installer and A/B boot manager for the **Acer Chromebook Spin 513 (`CP513-1H` / `CP513-1HL`, `R841T` / `R841LT` — Qualcomm Snapdragon 7c / `sc7180` / `trogdor-lazor`)**.

Because ARM64 Chromebooks boot through Coreboot + **Depthcharge** (with no UEFI or BIOS), standard x86/UEFI Omarchy ISOs cannot boot on LAZOR. This project provides a **bootable Depthcharge USB/SD installer image (`.img` / `.img.zst`)** and interactive console installer that installs Full Omarchy onto LAZOR's internal eMMC (or another drive) with:

- **Hardware-proven `linux-lazor` (`6.18.66-stb-cbq+`) kernel** — built-in Coreboot framebuffer/table support, `DRM_MSM`, `TI_SN65DSI86` & `PARADE_PS8640` eDP bridges, `panel_edp`, `cros_ec_keyb`, fixed regulators, onboard USB hub, eMMC, ext4, Btrfs, `dm-crypt`, and AES-XTS/SHA256
- **All `sc7180-trogdor-*.dtb` device trees** (covering every LAZOR `r1`/`r3`/`r9`/`r10`, standard, backlit `-kb`, `-lte`, and `limozeen` revision/SKU) packed in a standard-LZ4F Depthcharge FIT image
- **Bundled SC7180 Trogdor Wi-Fi/modem & `rmtfs` firmware** (both non-LTE `modem-nolte/` and LTE `modem/` blobs) plus automatic ChromeOS firmware harvesting & backup before wiping eMMC
- **Standard Omarchy LUKS2 + Btrfs layout** (`@`, `@home`, `@pkg`, `@log`, `@snapshots`, `@omarchy-boot`) with `greetd` autologin behind the LUKS2 unlock prompt
- **Fail-safe A/B Depthcharge boot manager (`omarchy-lazor-boot`)** with `mkinitcpio` and `pacman` hooks: kernel/initramfs updates pack & sign a new FIT image, flash the **inactive** `KERN-A`/`KERN-B` slot with byte-for-byte readback verification, set rollback tries (`-T 3`), and bless the running slot on successful boot (`omarchy-lazor-boot-bless.service`)

> **Important Note About Installing:** During the installation process, it may appear to pause, retry, or print non-fatal warnings/errors multiple times (for example: harmless `ath10k` scan messages, two separate package installation stages where packages appear to install a second time, automatic download retries over Wi-Fi, or `mkinitcpio` optional module warnings like `dm_integrity`). **Be patient and let it finish—it will work!** Wait until you see `Installation complete!` and `Reboot now into Omarchy? [y/N]:`. If anything ever interrupts Step 9 after packages are installed, the live menu also includes **Option 2: Finalize & Flash Boot Slots (Resume Existing Install on eMMC)** to finish flashing `KERN-A`/`KERN-B` in ~20 seconds without re-downloading packages.

---

## Quick Start (Pre-Built Release Image)

1. Download `omarchy-lazor-installer.img.zst` (and `.sha256`) from the [GitHub Releases](../../releases) page.
2. Verify the download:
   ```bash
   sha256sum -c omarchy-lazor-installer.img.zst.sha256
   ```
3. Flash directly to a **4 GiB+ USB stick or microSD card** (replace `/dev/sdX` with your target drive):
   ```bash
   zstdcat omarchy-lazor-installer.img.zst | sudo dd of=/dev/sdX bs=4M status=progress conv=fsync
   ```
   *(Or decompress first with `zstd -d omarchy-lazor-installer.img.zst` and flash `omarchy-lazor-installer.img` using `dd`, `caligula`, or balenaEtcher.)*

---

## Preparing the Chromebook 513 (LAZOR)

1. **Enable Developer Mode** (wipes ChromeOS local data):
   - Power off, hold **Esc + Refresh + Power**.
   - At the recovery screen press **Ctrl+D**, then confirm to disable OS verification.
2. **Enable USB/SD external booting** (one-time, from ChromeOS):
   - Press **Ctrl+Alt+T** (or switch to VT2 with **Ctrl+Alt+Forward**), open `shell`, and run:
     ```bash
     sudo crossystem dev_boot_usb=1 dev_boot_signed_only=0
     ```
3. **Boot the Omarchy Installer**:
   - Insert your flashed USB stick or SD card, reboot, and press **Ctrl+U** at the Developer Mode screen.
   - Select **1) Install Omarchy to Internal Storage (LUKS2 + Btrfs)** and follow the prompts.
   - **Be patient during installation**—Full Omarchy installs ~877 packages across Stage 1 and Stage 2, and may display transient warnings or retry downloads before reaching `Installation complete!`.
   - Remove the USB drive on reboot and press **Ctrl+D** (or wait) at the Developer Mode screen to unlock LUKS2 and boot straight into Omarchy Hyprland!

---

## Building from Source

### Option A: Reproducible Container Build (Recommended on x86_64)

```bash
make container-image
```

### Option B: Direct Build on Arch Linux / Omarchy (with `qemu-user-static-binfmt`)

```bash
make image
```

### Automated Unit & Fixture Tests

```bash
make test
```

---

## Architecture Overview

| Component | Path | Purpose |
| --- | --- | --- |
| Depthcharge FIT & `cgpt` library | `scripts/lib/depthcharge.sh` | Generates standard-LZ4F multi-DTB FIT images, signs with `vbutil_kernel --arch arm`, creates Depthcharge GPT layouts |
| LAZOR package builder | `scripts/build-packages.sh` | Packages `linux-lazor`, `linux-omarchy-dtbs-lazor`, `omarchy-lazor-boot`, and `omarchy-lazor-support` into `.pkg.tar.zst` archives |
| Host installer image builder | `scripts/build-installer-image.sh` | Builds flashable GPT USB/SD `.img` (`KERN-A` 19 MiB direct-boot FIT + `OMARCHY-LIVE` ext4 rootfs) |
| On-device live installer | `installer/omarchy-lazor-installer` | Console wizard: Wi-Fi setup, ChromeOS firmware harvest/backup, Depthcharge GPT + LUKS2 + Btrfs, Full Omarchy Stage 1+2 `pacstrap` with 3× retry, `omarchy-apply-system`, `omarchy-provision-user`, `greetd` autologin, and A/B `KERN-A`/`KERN-B` flashing |
| Resume / finalize helper | `installer/omarchy-lazor-finalize-boot` | Unlocks an existing eMMC install and flashes/verifies `KERN-A` & `KERN-B` without re-downloading packages |
| A/B Depthcharge boot manager | `packages/omarchy-lazor-boot/` | Hardened `bash -p` manager + `mkinitcpio` post hook + `pacman` hook + first-boot `bless` systemd unit |
| LAZOR hardware support | `packages/omarchy-lazor-support/` | Bundled SC7180 Trogdor modem/Wi-Fi & `rmtfs` firmware, `rmtfs` drop-in, `cros_ec::kbd_backlight` udev rules, Freedreno/Turnip env, Hyprland Spin 513 defaults, firmware extractor |

---

## Day-to-Day Updates & Recovery

- **Updates (`pacman -Syu`):** Automatic. `omarchy-lazor-boot` rebuilds the signed FIT image, flashes the inactive slot with readback verification, and marks it for trial boot (`-T 3`). On successful boot, `omarchy-lazor-boot-bless.service` permanently blesses the slot (`-S 1 -T 0`).
- **Inspect boot slots:**
  ```bash
  sudo omarchy-lazor-boot status
  sudo omarchy-lazor-boot verify
  ```
- **Rescue:** Keep your installer USB stick! Booting it with **Ctrl+U** gives you **Option 2 (Finalize & Flash Boot Slots)** and **Option 3 (Root Rescue Shell)**, plus passwordless `root` on `tty2` (**Ctrl+Alt+Forward**).
