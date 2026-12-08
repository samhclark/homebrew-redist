class TinfoilProxy < Formula
  desc "Desktop tray app for the verified Tinfoil enclave proxy"
  homepage "https://github.com/tinfoilsh/tinfoil-proxy"
  url "https://github.com/tinfoilsh/tinfoil-proxy/archive/refs/tags/v0.3.0.tar.gz"
  sha256 "6526372539be9b1b023468d3942dcdeeb9da8babd803a0b4986d2d253484e32d"
  license "Apache-2.0"

  depends_on "go" => :build
  depends_on "node@24" => :build
  depends_on :linux

  def install
    cd "app" do
      # electron-builder downloads the Electron runtime pinned by package-lock.json.
      ENV["ELECTRON_SKIP_BINARY_DOWNLOAD"] = "1"
      ENV["GOTOOLCHAIN"] = "local"
      inreplace "src/main/index.ts", "  startAutoUpdater()\n", ""

      system "npm", "ci"
      system "npm", "run", "build"
      arch = Hardware::CPU.arm? ? "arm64" : "x64"
      system "node_modules/.bin/electron-builder", "--linux", "--#{arch}", "--dir", "--publish", "never"

      unpacked = Hardware::CPU.arm? ? "linux-arm64-unpacked" : "linux-unpacked"
      libexec.install Dir["dist/#{unpacked}/*"]
      bin.install_symlink libexec/"tinfoil-proxy"
      pkgshare.install "assets/icon.png"
    end

    (share/"applications/sh.tinfoil.proxy.desktop").write <<~EOS
      [Desktop Entry]
      Type=Application
      Name=Tinfoil Proxy
      Exec=#{opt_bin}/tinfoil-proxy
      Icon=#{opt_pkgshare}/icon.png
      Terminal=false
      Categories=Network;
    EOS
  end

  test do
    electron_version = shell_output("ELECTRON_RUN_AS_NODE=1 #{bin}/tinfoil-proxy -p process.versions.electron")
    assert_match(/^\d+\.\d+\.\d+$/, electron_version)
    assert_predicate libexec/"resources/app.asar", :file?
    assert_predicate libexec/"resources/assets/icon-tray.png", :file?
    assert_equal "tinfoil-proxy version #{version}\n", shell_output("#{libexec}/resources/bin/tinfoil-proxy --version")
  end
end
