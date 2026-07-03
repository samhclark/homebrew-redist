SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c

TAP := samhclark/redist
FORMULA ?= smolvm
BUILD_DIR ?= $(CURDIR)/.build

PODMAN ?= podman
VULKAN_COMPUTE_LOCAL_IMAGE ?= localhost/smolvm-vulkan-smoke:dev
VULKAN_COMPUTE_IIDFILE := $(BUILD_DIR)/vulkan-smoke-image-id

BREW_CHECK_ENV := HOMEBREW_CACHE="$(BUILD_DIR)/homebrew-cache" \
  HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_FROM_API=1

.PHONY: help deps build check formula-check
.PHONY: build-vulkan-smoke-image
.PHONY: smoke-installed smoke-gpu-installed smoke-vulkan-installed
.PHONY: smoke-vulkan-compute-installed
.PHONY: clean

help:
	@printf '%s\n' \
	  '$(TAP) tap helper (FORMULA=$(FORMULA); override with FORMULA=<name>)' \
	  '' \
	  '  make deps          Install Homebrew dependencies from Brewfile' \
	  '  make build         Build and install the Formula from source' \
	  '  make check         Verify the installed Formula linkage and smolvm GPU runtime' \
	  '  make formula-check Run style, audit, and the installed Formula test' \
	  '  make smoke-installed Boot the Homebrew-installed smolvm and run a guest command' \
	  '  make smoke-gpu-installed Verify virtio-gpu devices in an Alpine guest' \
	  '  make smoke-vulkan-installed Run vulkaninfo through Venus in a Fedora guest' \
	  '  make build-vulkan-smoke-image Build the Vulkan compute image with Podman' \
	  '  make smoke-vulkan-compute-installed Dispatch a Vulkan compute shader through Venus' \
	  '  make clean         Remove generated .build state' \
	  '' \
	  'The Formulae are the authoritative build implementation; these targets' \
	  'are thin wrappers around brew plus the maintainer smoke tests.' \
	  'Smoke test knobs (SMOLVM_BIN, timeouts, images) are documented in' \
	  'scripts/smoke.sh and can be set in the environment or as make arguments.'

deps:
	brew bundle --file="$(CURDIR)/Brewfile"

build:
	brew reinstall --build-from-source "$(TAP)/$(FORMULA)"

check:
	brew linkage --test "$(FORMULA)"
	scripts/smoke.sh preflight

formula-check:
	env $(BREW_CHECK_ENV) brew style "Formula/$(FORMULA).rb"
	@tap_repo="$$(brew --repo $(TAP))"; \
	if ! cmp -s "Formula/$(FORMULA).rb" "$$tap_repo/Formula/$(FORMULA).rb"; then \
	  printf '%s\n' \
	    "The registered tap does not contain this Formula revision." \
	    "Sync Formula/$(FORMULA).rb to $$tap_repo before running audit or test."; \
	  exit 1; \
	fi
	env $(BREW_CHECK_ENV) brew audit --strict --formula "$(TAP)/$(FORMULA)"
	env $(BREW_CHECK_ENV) brew test "$(TAP)/$(FORMULA)"

build-vulkan-smoke-image:
	@command -v "$(PODMAN)" >/dev/null || { \
	  printf '%s is required to build the Vulkan smoke image\n' "$(PODMAN)" >&2; \
	  exit 1; \
	}
	mkdir -p "$(BUILD_DIR)"
	rm -f "$(VULKAN_COMPUTE_IIDFILE)"
	# Tag separately so strict containers-policy.json files do not reject a
	# cached unsigned local image during Podman's final named-image copy.
	"$(PODMAN)" build --format oci \
	  --iidfile "$(VULKAN_COMPUTE_IIDFILE)" \
	  --file Resources/vulkan-smoke/Containerfile \
	  Resources/vulkan-smoke
	"$(PODMAN)" tag "$$(cat "$(VULKAN_COMPUTE_IIDFILE)")" \
	  "$(VULKAN_COMPUTE_LOCAL_IMAGE)"
	"$(PODMAN)" image inspect "$(VULKAN_COMPUTE_LOCAL_IMAGE)" \
	  --format '{{.Id}} {{.Architecture}} {{json .Config.Entrypoint}}'

smoke-installed:
	scripts/smoke.sh boot

smoke-gpu-installed:
	scripts/smoke.sh gpu

smoke-vulkan-installed:
	scripts/smoke.sh vulkan

smoke-vulkan-compute-installed:
	scripts/smoke.sh vulkan-compute

clean:
	rm -rf "$(BUILD_DIR)"
