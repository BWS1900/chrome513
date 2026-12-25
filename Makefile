SHELL := /bin/bash
.PHONY: help dtbs packages image container-build container-image test lint clean

KERNEL_TAG ?= v7.3
IMAGE_SIZE_MIB ?= 3584
OUT_IMG ?= build/omarchy-lazor-installer.img
CONTAINER_ENGINE ?= $(shell command -v podman || command -v docker)
CONTAINER_TAG ?= omarchy-lazor-builder:latest

help:
	@echo "Omarchy Depthcharge Installer for Acer Chromebook Spin 513 (LAZOR)"
	@echo ""
	@echo "Targets:"
	@echo "  make dtbs             Fetch mainline $(KERNEL_TAG) DTS and compile all 12 LAZOR .dtb files"
	@echo "  make packages         Build local [lazor] aarch64 packages (dtbs, boot, support)"
	@echo "  make image            Build bootable Depthcharge USB/SD installer .img (requires sudo)"
	@echo "  make container-image  Build the .img inside a privileged Podman/Docker container"
	@echo "  make test             Run automated unit, fixture, and syntax verification tests"
	@echo "  make lint             Run bash -n syntax checks (and shellcheck if installed)"
	@echo "  make clean            Remove build/ artifacts"

dtbs:
	./scripts/build-dtbs.sh --tag "$(KERNEL_TAG)" --out-dir build/dtbs

packages: dtbs
	./scripts/build-packages.sh --dtb-dir build/dtbs --out-repo build/repo

image:
	sudo ./scripts/build-installer-image.sh \
		--kernel-tag "$(KERNEL_TAG)" \
		--size-mib "$(IMAGE_SIZE_MIB)" \
		--output "$(OUT_IMG)"

container-build:
	$(CONTAINER_ENGINE) build -t "$(CONTAINER_TAG)" -f container/Dockerfile .

container-image: container-build
	$(CONTAINER_ENGINE) run --rm --privileged \
		-v /dev:/dev \
		-v "$(CURDIR):/work" -w /work \
		-e HOST_UID="$$(id -u)" -e HOST_GID="$$(id -g)" \
		"$(CONTAINER_TAG)" \
		./scripts/build-installer-image.sh \
			--kernel-tag "$(KERNEL_TAG)" \
			--size-mib "$(IMAGE_SIZE_MIB)" \
			--output "$(OUT_IMG)"

lint:
	./tests/test-depthcharge-and-installer.sh --lint-only

test:
	./tests/test-depthcharge-and-installer.sh

clean:
	rm -rf build/
