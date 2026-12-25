# homebrew-redist

[![Linux x86_64](https://github.com/samhclark/homebrew-redist/actions/workflows/tests.yml/badge.svg)](https://github.com/samhclark/homebrew-redist/actions/workflows/tests.yml)

Personal [Homebrew](https://brew.sh) tap that redistributes software not available in homebrew-core — either because the upstream ships no Homebrew formula at all, or because it only targets macOS and I want a Linux build too.

## Usage

```bash
brew install samhclark/redist/<formula>
```

`brew` auto-taps `samhclark/redist` on first install.

## Formulae

| Formula | Upstream | Platforms |
|---|---|---|
| `goose-desktop` | [aaif-goose/goose](https://github.com/aaif-goose/goose) | Linux arm64, Linux x86_64 |
| `smolvm` | [smol-machines/smolvm](https://github.com/smol-machines/smolvm) | macOS arm64, Linux arm64, Linux x86_64 |
| `smolvm-libkrunfw` | [smol-machines/libkrunfw](https://github.com/smol-machines/libkrunfw) | macOS arm64, Linux arm64, Linux x86_64 |
| `smolvm-virglrenderer` | [virglrenderer](https://gitlab.freedesktop.org/virgl/virglrenderer) | Linux arm64, Linux x86_64 |
| `tinfoil-proxy` | [tinfoilsh/tinfoil-proxy](https://github.com/tinfoilsh/tinfoil-proxy) | Linux arm64, Linux x86_64 |

### Goose Desktop on Linux

Install with `brew install samhclark/redist/goose-desktop` and launch
`goose-desktop` from your desktop session. The formula builds the desktop app
and its bundled Goose backend from source and packages upstream's pinned
Electron runtime. Update with `brew upgrade goose-desktop`.

Electron uses system desktop libraries, including GTK 3, NSS, GBM and ALSA.
On Fedora these are provided by packages including `gtk3`, `nss`, `mesa-libgbm`
and `alsa-lib`. If your desktop does not discover Homebrew's application
entry, link it into your user applications directory:

```bash
applications="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
mkdir -p "$applications"
ln -s "$(brew --prefix goose-desktop)/share/applications/goose-desktop.desktop" "$applications/"
```

### Tinfoil Proxy on Fedora

Install with `brew install samhclark/redist/tinfoil-proxy` and run
`tinfoil-proxy` from your desktop session. The formula builds the tray app and
Go proxy from source and bundles the Electron runtime pinned by upstream.
Update the app with `brew upgrade tinfoil-proxy`.

The app uses Fedora's desktop libraries, including GTK 3, NSS, GBM and a GTK 3
AppIndicator library (`libayatana-appindicator-gtk3` or `libappindicator-gtk3`).
On GNOME, enable the **AppIndicator and KStatusNotifierItem Support** extension
to show the tray icon.

If GNOME does not pick up Homebrew's desktop entry, link it into your user
applications directory:

```bash
applications="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
mkdir -p "$applications"
ln -s "$(brew --prefix tinfoil-proxy)/share/applications/sh.tinfoil.proxy.desktop" "$applications/"
```

## Development

The current smolvm source-build status, reproduction steps, project roadmap,
remaining binary inputs, and GPU packaging notes are in
[docs/smolvm-source-build.md](docs/smolvm-source-build.md).
