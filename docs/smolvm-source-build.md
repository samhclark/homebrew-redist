# smolvm source-build reference

Maintainer reference for this tap. It covers how the Formulae are structured,
how to build and verify locally, how CI and bottle publishing work, and the
hard-won build details that are not obvious from the Formula code. Version
numbers, commit pins, and hashes live in the Formula files, which are the
authoritative build implementation; this document describes the design and
the process around them.

## Architecture

The tap packages smolvm, an OCI-native microVM runtime, built from pinned
source rather than upstream binary archives. Three Formulae split the work:

- `Formula/smolvm.rb` builds the smolvm CLI and the smol-machines libkrun
  fork. On Linux, libkrun is built with `blk,net,gpu,input` against the tap's
  virglrenderer; macOS arm64 builds `blk,net`. It embeds a statically linked
  Rust `krun-init` for the guest architecture, generates the storage and
  overlay ext4 templates at install time, and stages the guest rootfs as
  `agent-rootfs.tar` in the keg.
- `Formula/smolvm-libkrunfw.rb` builds the smol-machines libkrunfw fork,
  including its patched Linux guest kernel, on macOS arm64, Linux arm64, and
  Linux x86_64. The kernel build is slow, so isolating it lets the bottle be
  reused across `smolvm` rebuilds. The pinned Linux configurations enable DRM
  and virtio-gpu.
  On macOS it cross-builds the arm64 Linux kernel and compiles the generated
  bundle into a Mach-O dylib.
- `Formula/smolvm-virglrenderer.rb` pins upstream virglrenderer for Linux,
  built with Venus and the process-worker render server. It exists because
  Homebrew core does not package virglrenderer, and smolvm's libkrun fork
  needs its context-polling APIs.

`smolvm` consumes its dependencies through version-stable symlinks in its own
`libexec/lib`: libkrunfw from the dependency's `opt_lib`, plus libepoxy,
libbz2, libvirglrenderer, and `virgl_render_server` on Linux. This matches
the loader's single-directory lookup without copying libraries into the keg.

The Formulae are named for smolvm (`smolvm-libkrunfw`, not `libkrunfw`)
because they pin patched forks and smolvm-specific configuration; presenting
them as generic upstream packages would be misleading.

## Local developer workflow

The Makefile is a set of thin wrappers around `brew` plus the maintainer
smoke tests; it has no parallel build of its own. Generated state (Homebrew
cache for `formula-check`, the Vulkan image ID file) lives under `.build/`,
which is ignored by Git and removed by `make clean`.

Install the known Homebrew dependencies, then build and verify:

```sh
make deps           # brew bundle --file=Brewfile
make build          # brew reinstall --build-from-source samhclark/redist/smolvm
make check          # brew linkage --test plus the smolvm GPU-runtime preflight
```

`make build` accepts `FORMULA=<name>` to build one of the other Formulae from
source, as do `make check` and `make formula-check`.

`make formula-check` styles the local Formula, then compares it with the
Formula in `brew --repo samhclark/redist` before running audit and test. If
the target reports a mismatch, sync the registered tap checkout first
(`git -C "$(brew --repo samhclark/redist)" pull --ff-only`).

After installing or upgrading, run the boot smoke test on a Linux host with
KVM or an Apple Silicon Mac with Hypervisor.framework available.
They live in `scripts/smoke.sh`, which documents the overridable knobs
(binary path, timeouts, images); overrides can be set in the environment or
as make arguments.

```sh
make smoke-installed
```

Boots the bundled bare Alpine guest with one vCPU and 512 MiB and requires
the `smolvm-boot-smoke-ok` marker. On Linux it first verifies the render
server, libkrun's GPU feature, and `/dev/kvm` access. No OCI pull or guest
networking is involved, and guest cache/data state is isolated under a
temporary home.

On macOS, Homebrew's formula test checks the CLI signature and loads the
packaged libkrun dylib. Run the boot smoke test on a Mac to verify that the
installed CLI can launch a guest through Hypervisor.framework.

```sh
make smoke-gpu-installed
```

Linux only. Pulls `alpine:latest`, starts an ephemeral GPU-enabled VM, and
requires both `/dev/dri/renderD128` and `/dev/dri/card0` inside the guest.

```sh
make smoke-vulkan-installed
```

Linux only. Pulls `fedora:42`, enables the `slp/mesa-libkrun-vulkan` COPR,
installs Mesa Vulkan drivers, and runs `vulkaninfo --summary`. Requires the
Mesa Venus driver, a `Virtio-GPU Venus` device, and Vulkan 1.2 or newer. This
is deliberately a maintainer diagnostic, not a Formula or CI test: it
downloads mutable Fedora and COPR packages and imports the COPR signing key
inside the disposable guest.

```sh
make build-vulkan-smoke-image
make smoke-vulkan-compute-installed
```

The stronger, deterministic compute check. The first target builds
`localhost/smolvm-vulkan-smoke:dev` with Podman from
`Resources/vulkan-smoke/Containerfile`, which assembles and validates a
SPIR-V shader and compiles a small Vulkan C probe. The smoke target pulls the
registry-published `ghcr.io/samhclark/smolvm-vulkan-smoke:main` (so it
matches what smolvm can pull inside its guest), dispatches the shader through
Venus, reads back 256 integers, verifies every result, and rejects llvmpipe.
Override `VULKAN_COMPUTE_IMAGE` with an immutable digest from the image
workflow when reproducing a specific result.

## Continuous integration

`.github/workflows/tests.yml` runs Homebrew's `brew test-bot` on native
GitHub-hosted Linux x86_64, Linux arm64, and macOS 26 arm64 runners. The
Linux jobs use `ubuntu-24.04` and `ubuntu-24.04-arm` with Homebrew's official
container; the macOS job uses the native `macos-26` runner. The workflow runs
for pull requests, pushes to `main`, and manual dispatches.

The first job detects Formula input changes with
`.github/scripts/formula-inputs.sh`. It compares Formula files after removing
Homebrew-generated `bottle do` blocks, so generated bottle-block commits,
docs-only changes, and workflow-only changes do not rebuild smolvm. Pull
requests and pushes build only the Formulae whose non-bottle inputs changed.
Manual dispatches default to every bottled Formula but can select one. The
detection job also emits the platform matrix, so each platform job only runs
when at least one of its Formulae changed.

Each platform runs a single `brew test-bot --only-formulae` invocation with
every changed Formula. test-bot builds them in dependency order and accepts
bottles built earlier in the same run as compatible, so a run that changes
`smolvm` together with its tap dependencies builds the dependency bottles
first and then builds `smolvm` against them — all bottles come from the one
run.

test-bot silently ignores build failures for Formulae without a published
bottle at the current version, so a green build step alone does not prove
every Formula built. A follow-up step requires a `<formula>--*.bottle.json`
file for each tested Formula and fails the job otherwise. Bottles are
retained as seven-day workflow artifacts. The test workflow deliberately has
read-only repository permissions.

`.github/workflows/publish.yml` is the bottle release entry point. It
publishes bottle artifacts from a selected successful test run. The default
`formula=changed` mode publishes every Formula represented by that run's
bottle artifacts, in dependency order: `smolvm-virglrenderer`,
`smolvm-libkrunfw`, then `smolvm`. The workflow:

1. Confirms the run used `tests.yml`, succeeded on `main`, and is an ancestor
   of the current revision.
2. Downloads all `*bottles-*` artifacts from that run.
3. Selects Formulae from bottle JSON files whose `tap_git_revision` matches
   the selected run.
4. Refuses to publish if any selected Formula's non-bottle inputs changed
   after the run. Existing bottle blocks are ignored for this check, so
   sequential publishes and generated bottle-block commits do not invalidate
   the run.
5. Requires exactly each selected Formula's supported bottle tags, all built
   from the selected revision.
6. Runs Homebrew's `brew pr-upload` for each selected Formula, creating the
   `<formula>-<version>` GitHub release and committing generated bottle
   blocks, then pushes those commits to `main`.

Release within the test artifacts' seven-day retention window:

```sh
gh run list --workflow tests.yml --branch main --status success --limit 5
gh workflow run publish.yml -f run_id=<run-id>
gh run watch
```

Use `-f formula=<name>` only when intentionally releasing one Formula from
the run. The workflow's `GITHUB_TOKEN` needs the repository's normal
`contents: write` permission; the manual dispatch and source checks prevent
routine pushes from republishing an existing version.

`.github/workflows/vulkan-smoke-image.yml` builds the Linux amd64 Vulkan
compute image with Buildah and publishes `main` and `sha-<commit>` tags to
GHCR. The package must be public in its GitHub package settings so smolvm's
disposable guest can pull it anonymously.

The workflows deliberately do not attempt a guest boot: GitHub-hosted runners
do not provide a reliable nested-KVM plus `/dev/dri/render*` contract. CI
builds and publishes; the four `smoke-*-installed` targets cover bare guest
boot, device forwarding, Vulkan initialization, and a real compute dispatch
on the maintainer's KVM/GPU host.

## Updating smolvm

Do not assume a future version number exists. Start an update only after
upstream has published a concrete tag and matching runtime archives.

1. Inspect the tag's `.gitmodules` and gitlink entries:

   ```sh
   git -C ../../smol-machines/smolvm fetch --tags
   git -C ../../smol-machines/smolvm show <tag>:.gitmodules
   git -C ../../smol-machines/smolvm ls-tree <tag> libkrun libkrunfw
   ```

2. Update the smolvm URL/version/hash, pinned libkrun revision/hash, and
   per-platform runtime archive hashes in `Formula/smolvm.rb`. Update the
   pinned libkrunfw revision/hash and kernel version/hash in
   `Formula/smolvm-libkrunfw.rb`. Never copy hashes or submodule revisions
   from a different upstream tag.
3. Use the exact tag's `Cargo.lock` when upstream includes one. If a future
   tag omits it, generate a fresh lockfile from that exact tag and review
   dependency changes before committing.
4. Recheck every source patch in the Formulae. Remove patches that upstream
   fixed, and fail explicitly if an expected replacement no longer matches.
5. Run the local source and Formula checks:

   ```sh
   make deps
   make build
   make check
   make formula-check
   make smoke-installed
   make smoke-gpu-installed
   make smoke-vulkan-installed
   make smoke-vulkan-compute-installed
   ```

6. Push the version update and wait for `tests.yml` to pass on all three
   platforms for the changed Formulae.
7. Release the successful bottle run within seven days:

   ```sh
   gh workflow run publish.yml -f run_id=<successful-tests-run-id>
   ```

8. Pull Homebrew's generated bottle-block commits, reinstall normally,
   confirm Homebrew pours the bottle, and rerun the applicable installed
   smoke tests.

Keep the version update, build fixes, and generated bottle blocks as distinct
commits where practical.

## Build dependencies

The exact Homebrew dependencies are recorded in `Brewfile`; the Formulae also
declare their own build dependencies, so `Brewfile` is a convenience for
pre-warming a development host, not an input to the build. The less obvious
entries:

- `zig`: links libkrun's static Linux `krun-init`, including from macOS.
- `bc`, `bison`, `cpio`, `flex`, `gpatch`, `xz`: Linux kernel build tools.
- `elfutils`, `openssl@3`, `zlib-ng-compat`, `zstd`: kernel host-tool
  dependencies that must be visible through pkg-config.
- `llvm` (Linux): provides libclang for libkrun's bindgen-generated GPU
  bindings.
- `bzip2`, `libepoxy` (Linux): runtime dependencies introduced by libkrun's
  GPU feature; smolvm loads libepoxy explicitly before virglrenderer.
- `aarch64-elf-binutils`, `aarch64-elf-gcc`, `make` (macOS): cross-build the
  arm64 Linux guest kernel; Apple's bundled make is too old to trust.
- `libdrm`, `mesa`, `meson`, `ninja`, `libyaml`, `vulkan-loader` (Linux):
  virglrenderer's own build graph, recorded so it can be reproduced
  independently.

The macOS build additionally downloads the pinned musl source archive and
uses only its standalone `include/elf.h` for Linux kernel host tools; musl is
a source resource, not a Homebrew dependency. A host C compiler,
GNU-compatible `make`, tar, and curl are expected from the operating system.

## Build details worth knowing

### Source archives replace Git submodules

GitHub tag archives do not contain submodule contents. `smolvm.rb` declares
the pinned libkrun submodule commit as an independent resource instead of
invoking Git or relying on a sibling checkout. The `smolvm-sdk` submodule is
not needed for the CLI build.

### krun-init is rebuilt and embedded

The guest init build disables Homebrew's host CPU tuning. Libkrun exposes a
portable CPU to the VM, which can mask instructions available on the host.

libkrun 2 replaces the old C `init.krun` with the Rust `krun-init` crate and
embeds that ELF in libkrun. Homebrew's Rust does not ship the musl
standard-library targets, so the Formula builds std from the packaged Rust
source (`RUSTC_BOOTSTRAP=1` with `-Z build-std`) and links with a `zig cc`
shim as the cargo target linker. The result must be a statically linked Linux
ELF for the guest architecture; it reaches the libkrun build through
`KRUN_INIT_BINARY_PATH` and is not installed as a separate file.

The shim drops the C runtime startup objects Rust names on the link line,
because Homebrew's Rust ships no musl self-contained objects and Zig provides
its own. Rust can request static PIE startup objects (`rcrt1.o`,
`crtbeginS.o`) or non-PIE startup objects (`crt1.o`, `crtbegin.o`). The filter
covers both sets.

### libkrun

`KRUN_INIT_BINARY_PATH` is mandatory because libkrun embeds the init ELF at
compile time. On Linux, `LIBCLANG_PATH` is required by bindgen, and
`LIBRARY_PATH` must include virglrenderer's lib directory because the pinned
rutabaga build emits `-lvirglrenderer` without propagating the native search
directory to libkrun's final cdylib link. `RUSTFLAGS="-C
relro-level=partial"` matches the upstream distribution build. The tap keeps
libkrun's normal virglrenderer `NEEDED` entry (upstream deletes it with
`patchelf` to make GPU optional at runtime); here virglrenderer is a
mandatory Linux dependency, so the fragile step is avoided.

### libkrunfw and the Linux kernel

The pinned kernel tarball is copied into libkrunfw's `tarballs/` directory,
and pyelftools is staged from its source archive onto `PYTHONPATH`. Traps:

- Run `make` from inside the libkrunfw source directory, not `make -C
  libkrunfw`: `-C` adds an implicit `-w` to `MAKEFLAGS`, which the upstream
  Makefile forwards to the kernel as command arguments, and the kernel then
  tries to build a target named `w`.
- Do not build the kernel with Homebrew's compiler shim. Superenv removes the
  kernel's per-file `-O0` and adds `-O2`, which makes
  `crypto/jitterentropy.c` fail its intentional safety check. The Formula
  removes `Superenv.shims_path` from `PATH` and sets `CC`/`HOSTCC` to the
  real system compiler for this step.
- With the real compiler, kernel host tools do not receive Superenv's runtime
  library paths. `objtool` links against Homebrew's `libelf.so.1` and then
  executes repeatedly during the build, so the elfutils lib directory must
  stay in `LD_LIBRARY_PATH` or `objtool` fails to start.

On macOS arm64 the upstream Darwin target is unusable (it boots a VM via
`build_on_krunvm.sh`), so the Formula builds the kernel directly with
Homebrew `aarch64-elf-gcc` and GNU make, patches the Darwin host-tool
conflicts (`uuid_t` in `scripts/mod/file2alias.c`, a tiny host-only
`byteswap.h`, musl's standalone `elf.h` for the ELF relocation constants that
Homebrew `libelf` lacks), then runs libkrunfw's `bin2cbundle.py --os Darwin`
and compiles the bundle into `libkrunfw.5.dylib` with the native compiler.

### macOS libkrunfw bottle relocation

The dylib has only enough Mach-O header space for its original short install
ID. If Homebrew rewrites it to an absolute `opt` path during installation,
bottling later fails because the longer `@@HOMEBREW_PREFIX@@` relocation
placeholder no longer fits. The Formula sets the ID to
`@rpath/libkrunfw.5.dylib`, ad-hoc signs it, and declares `preserve_rpath`
(in both `smolvm-libkrunfw` and `smolvm`) so the compact ID survives install
and bottle relocation.

### The guest rootfs is archived, not unpacked

The Formula stores the Alpine guest rootfs as `agent-rootfs.tar` rather than
installing its directory tree into the keg: its executables are musl-linked
guest binaries, and `brew linkage --test` would mistake them for host
executables. smolvm discovers the tar beside its executable and performs
content-versioned atomic extraction into the user's cache on first use.

On macOS arm64 the Formula takes the arm64 Linux runtime archive for the
Linux guest rootfs.

## Remaining binary bootstrap

The build is not yet entirely from source. The matching upstream release
archive still provides the Alpine guest rootfs and its statically linked
`smolvm-agent`. Rebuilding the rootfs performs networked Alpine package
installation, which is a poor fit for Homebrew's build sandbox; the practical
fix is upstream publishing a separately checksummed rootfs artifact. Cargo
crates are locked but not vendored, so first-time source builds need network
access to crates.io and the pinned libkrun Git dependency for `krun-socket`.

## Deferred design decisions

- **No `smolvm-libkrun` split.** It would shorten the main Formula, but
  libkrun embeds the smolvm-specific init, exposes feature flags as package
  API, and couples its releases to libkrunfw. Extract it only if build time
  or another consumer justifies the coordination cost.
- **GPU dependencies are mandatory on Linux.** Homebrew has no good
  user-facing optional-feature model; a separate `smolvm-gpu` variant would
  duplicate or conflict with the main keg.
- **No macOS GPU yet.** virglrenderer's dynamic Vulkan loader searches for
  `libvulkan.so`, while macOS needs MoltenVK. A macOS Formula needs a loader
  patch or link-time MoltenVK integration, plus install-name/rpath handling,
  codesigning, and runtime testing on real hardware.
- **Vulkan compute image stays Linux amd64-only** until real Linux arm64 GPU
  hardware is available; an arm64 Mac does not validate the Linux
  KVM/virtio-gpu/Venus/Mesa path.
- **Pinning the compute smoke image by digest** is desirable for reproducible
  regression runs; validate a digest from a successful image workflow on the
  KVM/GPU host before making it the default.
- **`smolvm machine run` ignores the image entrypoint** (`no command
  specified` as of v1.3.8), so the compute smoke passes the probe command
  explicitly. Drop the override only if upstream honors entrypoints.

virglrenderer expands the guest-facing rendering attack surface, so its pin
needs regular security updates.

## Reference sources

- smolvm: <https://github.com/smol-machines/smolvm>
- smol-machines libkrun fork: <https://github.com/smol-machines/libkrun>
- smol-machines libkrunfw fork: <https://github.com/smol-machines/libkrunfw>
- Generic libkrun build documentation: <https://github.com/containers/libkrun>
- Existing Homebrew GPU stack (macOS precedent): <https://github.com/slp/homebrew-krun>
- virglrenderer upstream: <https://gitlab.freedesktop.org/virgl/virglrenderer>
