# Maintenance backlog

Improvements aimed at reducing the recurring effort per upstream release.
Ranked by expected burden reduction. Building from source is a settled
decision — upstream's Linux x86_64 packaging has already been broken once,
so the tap does not trust upstream binaries where a source build is
practical — and these items amortize that decision's cost rather than
revisit it.

## 1. Raise the bottle artifact retention from 7 days

`tests.yml` keeps bottle artifacts for 7 days, and the release process
requires publishing within that window. If a release run is not published
in time, everything must be rebuilt just to re-produce artifacts that
already existed. Set `retention-days: 90` (the GitHub maximum) on the
upload step to remove the deadline.

## 2. Automate noticing upstream releases

Discovering that a new smolvm or virglrenderer version exists is currently
a manual act. Add `livecheck` blocks to the formulae and a small scheduled
workflow (weekly cron) that runs `brew livecheck --tap` and opens an issue
when a new version appears. This also covers virglrenderer's security pin,
which the source-build doc flags as needing regular updates but which has
no mechanism behind it today.

## 3. Script the version bump

The update procedure is eight documented steps, and the fiddly part —
reading the tag's `.gitmodules` and gitlink entries, then updating URL and
hash pairs across two formulae without mixing tags — is mechanical work a
script does better. A `scripts/bump-smolvm.sh <tag>` that queries the
GitHub API for the submodule pins, downloads the archives, computes the
sha256 values, and rewrites both formulae would shrink the human part of
an update to: review the diff, recheck that the source patches still
apply, run the smoke tests.

## 4. Add a cheap bitrot canary

The smolvm bottles symlink against homebrew-core opt paths (mesa,
libepoxy, bzip2; elfutils at build time). A homebrew-core soname bump can
break an installed bottle with no change in this repository, discovered
only as a user at the worst time. Add a weekly scheduled job that installs
the published bottles and runs `brew linkage --test` plus `brew test` — no
source build. Do not cron the full test-bot build; that is the expensive
path and adds nothing here.

## 5. Try the boot smoke in CI

The source-build doc says GitHub-hosted runners do not provide a reliable
nested-KVM contract, but hosted Linux runners have exposed `/dev/kvm`
since early 2024. The GPU and Vulkan smokes genuinely cannot run there (no
`/dev/dri/render*`), but `scripts/smoke.sh boot` needs only KVM. If a
plain `ubuntu-24.04` job — outside the Homebrew container, installing the
built bottle — can boot the bare Alpine guest, that removes the one manual
step required for every release, leaving the GPU smokes as occasional
maintainer diagnostics. Worth one experiment branch to find out.

## 6. Push burden upstream

The remaining binary bootstrap (a separately checksummed guest rootfs
artifact), the truncated v1.3.8 Darwin runtime archive, and `smolvm
machine run` ignoring the image entrypoint are all upstream issues. Filing
them costs an hour once; each one fixed deletes a permanent workaround
from the formulae. The rootfs artifact in particular is the only thing
standing between this tap and a fully-from-source build.

## Smaller notes

- **Known future churn, no action now.** `python@3.14` will need a bump
  when Homebrew deprecates it (audit will say so). The hardcoded
  `arm64_tahoe` tag in `.github/scripts/formula-inputs.sh` and the
  `macos-26` runner will both need touching on the next macOS cycle.
- **Kernel version appears in three places** in
  `Formula/smolvm-libkrunfw.rb`: the resource URL, the `linux-6.12.91`
  path in `install_macos`, and the tarball name in `install_linux`.
  Deriving the directory and tarball names from the resource version would
  cut the edit points per kernel bump from three to one.
- **The Brewfile is a second dependency list** and has already drifted
  slightly (`perl` is present but undocumented in the source-build doc's
  dependency notes). The formulae declare their own dependencies, so
  `brew install --only-dependencies` on each formula could replace it;
  if kept, accept that it is best-effort.
