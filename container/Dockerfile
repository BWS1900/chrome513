# Reproducible Arch Linux build container for constructing the Depthcharge
# Omarchy installer image (.img) for Acer Chromebook Spin 513 (LAZOR).
#
# Run with privileged mode (for loop devices, mount, and arch-chroot):
#   podman run --rm --privileged -v "$PWD:/work" -w /work omarchy-lazor-builder \
#     ./scripts/build-installer-image.sh

FROM archlinux:latest

RUN pacman -Syu --noconfirm && \
    pacman -S --noconfirm --needed \
      arch-install-scripts \
      base-devel \
      btrfs-progs \
      coreutils \
      cryptsetup \
      curl \
      dosfstools \
      dtc \
      e2fsprogs \
      git \
      gptfdisk \
      jq \
      libarchive \
      lz4 \
      pacman-contrib \
      parted \
      python \
      qemu-user-static \
      squashfs-tools \
      uboot-tools \
      util-linux \
      xz \
      zstd && \
    pacman -Scc --noconfirm

WORKDIR /work
