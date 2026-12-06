#!/usr/bin/env bash
# ABOUTME: Preflight checks and KVM smoke tests for the Homebrew-installed
# ABOUTME: smolvm: bare guest boot, GPU device nodes, Vulkan, Vulkan compute.
set -euo pipefail

usage()
{
  cat >&2 <<'EOS'
usage: smoke.sh <variant>

  preflight        Verify the installed smolvm binary and, on Linux, that
                   libkrun reports its GPU feature
  boot             Boot the bundled bare Alpine guest and run a guest command
  gpu              Verify virtio-gpu device nodes in an Alpine guest (Linux)
  vulkan           Run vulkaninfo through Venus in a Fedora guest (Linux)
  vulkan-compute   Dispatch a Vulkan compute shader through Venus (Linux)

Overridable environment variables (defaults in parentheses):
  SMOLVM_BIN                    (brew --prefix smolvm)/bin/smolvm
  SMOKE_TIMEOUT (120)           SMOKE_GUEST_TIMEOUT (60s)
  GPU_SMOKE_TIMEOUT (180)       GPU_SMOKE_GUEST_TIMEOUT (120s)
  VULKAN_SMOKE_TIMEOUT (900)    VULKAN_SMOKE_GUEST_TIMEOUT (840s)
  VULKAN_COMPUTE_TIMEOUT (600)  VULKAN_COMPUTE_GUEST_TIMEOUT (540s)
  VULKAN_SMOKE_IMAGE (fedora:42)
  VULKAN_SMOKE_COPR (slp/mesa-libkrun-vulkan)
  VULKAN_COMPUTE_IMAGE (ghcr.io/samhclark/smolvm-vulkan-smoke:main)
EOS
  exit 2
}

host_os="$(uname -s)"

if [[ -z "${SMOLVM_BIN:-}" ]]
then
  prefix="$(brew --prefix smolvm 2>/dev/null || true)"
  SMOLVM_BIN="${prefix}/bin/smolvm"
fi

fail()
{
  printf '%s\n' "$*" >&2
  exit 1
}

require_installed()
{
  test -x "${SMOLVM_BIN}" ||
    fail "smolvm is not installed by Homebrew; run brew install samhclark/redist/smolvm"
}

require_linux()
{
  [[ "${host_os}" == "Linux" ]] ||
    fail "the $1 smoke test currently supports Linux only"
}

require_kvm()
{
  test -c /dev/kvm || fail "/dev/kvm is unavailable"
  test -r /dev/kvm && test -w /dev/kvm ||
    fail "/dev/kvm is not readable and writable by this user"
}

require_dri()
{
  test -c /dev/dri/renderD128 ||
    fail "/dev/dri/renderD128 is unavailable on the host"
}

gpu_runtime_check()
{
  local libdir
  libdir="$(brew --prefix smolvm)/libexec/lib"
  test -x "${libdir}/virgl_render_server" ||
    fail "${libdir}/virgl_render_server is missing or not executable"
  env LD_LIBRARY_PATH="${libdir}" python3 - "${libdir}/libkrun.so" <<'PY'
import ctypes, sys
lib = ctypes.CDLL(sys.argv[1])
lib.krun_has_feature.argtypes = [ctypes.c_uint64]
lib.krun_has_feature.restype = ctypes.c_int
assert lib.krun_has_feature(2) == 1, "libkrun GPU feature is disabled"
PY
}

# Boots a guest with an isolated temporary HOME/XDG state, echoes the guest
# output, and requires both a zero exit status and the marker in the output.
run_guest()
{
  local host_timeout_seconds="$1"
  local marker="$2"
  shift 2

  # Not local: the EXIT trap fires after this function has returned.
  tmpdir="$(mktemp -d)"
  trap 'rm -rf "$tmpdir"' EXIT
  mkdir -p "${tmpdir}/home"

  local host_timeout=()
  if command -v timeout >/dev/null
  then
    host_timeout=(timeout "${host_timeout_seconds}")
  fi

  local status=0
  local output
  output="$(env \
    HOME="${tmpdir}/home" \
    XDG_CACHE_HOME="${tmpdir}/cache" \
    XDG_DATA_HOME="${tmpdir}/data" \
    "${host_timeout[@]}" "${SMOLVM_BIN}" machine run "$@" 2>&1)" || status=$?
  printf '%s\n' "${output}"

  if ((status != 0))
  then
    fail "smolvm smoke test failed with exit status ${status}"
  fi
  grep -Fq -- "${marker}" <<<"${output}" ||
    fail "smoke marker ${marker} was not returned by the guest"
}

preflight()
{
  require_installed
  "${SMOLVM_BIN}" --version
  if [[ "${host_os}" == "Linux" ]]
  then
    gpu_runtime_check
  fi
}

smoke_boot()
{
  require_installed
  if [[ "${host_os}" == "Linux" ]]
  then
    require_kvm
    gpu_runtime_check
  fi

  local marker="smolvm-boot-smoke-ok"
  run_guest "${SMOKE_TIMEOUT:-120}" "${marker}" \
    --cpus 1 --mem 512 --timeout "${SMOKE_GUEST_TIMEOUT:-60s}" \
    -- echo "${marker}"
}

smoke_gpu()
{
  require_linux gpu
  require_installed
  require_kvm
  require_dri
  gpu_runtime_check

  local marker="smolvm-gpu-device-smoke-ok"
  run_guest "${GPU_SMOKE_TIMEOUT:-180}" "${marker}" \
    --gpu --gpu-vram 512 --net --image alpine:latest \
    --cpus 1 --mem 1024 --timeout "${GPU_SMOKE_GUEST_TIMEOUT:-120s}" \
    -- sh -c "test -c /dev/dri/renderD128 && test -c /dev/dri/card0 && echo ${marker}"
}

smoke_vulkan()
{
  require_linux vulkan
  require_installed
  require_kvm
  require_dri
  gpu_runtime_check

  local marker="smolvm-vulkan-smoke-ok"
  local copr="${VULKAN_SMOKE_COPR:-slp/mesa-libkrun-vulkan}"
  local guest_script
  guest_script="$(
    cat <<EOS
dnf install -y dnf-plugins-core
dnf copr enable -y "${copr}"
dnf install -y --allowerasing mesa-vulkan-drivers vulkan-tools
test -c /dev/dri/renderD128
test -c /dev/dri/card0
export XDG_RUNTIME_DIR=/tmp
vulkaninfo --summary 2>&1 | tee /tmp/vulkaninfo.txt
grep -qiE "deviceName[[:space:]]*=[[:space:]]*Virtio-GPU Venus" /tmp/vulkaninfo.txt
grep -qiE "driverName[[:space:]]*=[[:space:]]*venus" /tmp/vulkaninfo.txt
grep -qiE "apiVersion[[:space:]]*=[[:space:]]*1\.[2-9]" /tmp/vulkaninfo.txt
echo "${marker}"
EOS
  )"

  run_guest "${VULKAN_SMOKE_TIMEOUT:-900}" "${marker}" \
    --gpu --gpu-vram 2048 --net --image "${VULKAN_SMOKE_IMAGE:-fedora:42}" \
    --cpus 2 --mem 4096 --timeout "${VULKAN_SMOKE_GUEST_TIMEOUT:-840s}" \
    -- bash -eu -o pipefail -c "${guest_script}"
}

smoke_vulkan_compute()
{
  require_linux vulkan-compute
  require_installed
  require_kvm
  require_dri
  gpu_runtime_check

  run_guest "${VULKAN_COMPUTE_TIMEOUT:-600}" "smolvm-vulkan-compute-smoke-ok" \
    --gpu --gpu-vram 2048 --net \
    --image "${VULKAN_COMPUTE_IMAGE:-ghcr.io/samhclark/smolvm-vulkan-smoke:main}" \
    --cpus 2 --mem 4096 --timeout "${VULKAN_COMPUTE_GUEST_TIMEOUT:-540s}" \
    -- /usr/local/bin/smolvm-vulkan-compute
}

case "${1:-}" in
  preflight)
    preflight
    ;;
  boot)
    smoke_boot
    ;;
  gpu)
    smoke_gpu
    ;;
  vulkan)
    smoke_vulkan
    ;;
  vulkan-compute)
    smoke_vulkan_compute
    ;;
  *)
    usage
    ;;
esac
