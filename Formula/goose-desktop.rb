class GooseDesktop < Formula
  desc "Desktop app for the Goose AI agent"
  homepage "https://github.com/aaif-goose/goose"
  url "https://github.com/aaif-goose/goose/archive/refs/tags/v1.64.0.tar.gz"
  sha256 "31f1cc2fc33ab03f907f37531977ed89ab7006b0245babf9e134b6923ee95156"
  license "Apache-2.0"

  bottle do
    root_url "https://github.com/samhclark/homebrew-redist/releases/download/goose-desktop-1.64.0"
    rebuild 1
    sha256 cellar: :any, arm64_linux:  "de0f7cab55f7b80c45dc0d11d985ec7525f334119ab00ceab872c49d85441271"
    sha256 cellar: :any, x86_64_linux: "8da0c7c73e0192928370504d32b6d5f47e3dce758c8bf54dfe4119125a77fccb"
  end

  depends_on "cmake" => :build
  depends_on "llvm" => :build
  depends_on "node@24" => :build
  depends_on "pkgconf" => :build
  depends_on "pnpm@10" => :build
  depends_on "protobuf" => :build
  depends_on "rust" => :build
  depends_on "dbus"
  depends_on "libxcb"
  depends_on :linux
  depends_on "openssl@3"

  def install
    ENV.prepend_path "PATH", formula_opt_bin("node@24")
    # Keep the schema generator's TypeScript config lookup inside the build directory.
    inreplace "ui/goose-acp-client/generate-schema.ts",
              "path: OUTPUT_DIR,", 'path: OUTPUT_DIR, tsConfigPath: resolve(__dirname, "tsconfig.json"),'
    inreplace "ui/desktop/src/updates.ts", "UPDATES_ENABLED = true", "UPDATES_ENABLED = false"
    cd("ui/desktop") { system "pnpm", "install", "--frozen-lockfile" }

    ENV["LIBCLANG_PATH"] = formula_opt_lib("llvm")
    system "cargo", "install", "--bin", "goose",
                    *std_cargo_args(path: "crates/goose-cli", root: buildpath/"backend", features: "disable-update")
    (buildpath/"ui/desktop/src/bin").install "backend/bin/goose"

    cd "ui/desktop" do
      arch = Hardware::CPU.arm? ? "arm64" : "x64"
      system "pnpm", "run", "package", "--platform=linux", "--arch=#{arch}"

      libexec.install Dir["out/Goose-linux-#{arch}/*"]
      bin.install_symlink libexec/"Goose" => "goose-desktop"
    end

    (share/"applications/goose-desktop.desktop").write <<~EOS
      [Desktop Entry]
      Type=Application
      Name=Goose
      Exec=#{opt_bin}/goose-desktop %U
      Icon=#{opt_libexec}/resources/images/icon.png
      Terminal=false
      Categories=Development;
      MimeType=x-scheme-handler/goose;
    EOS
  end

  test do
    assert_predicate libexec/"resources/app.asar", :file?
    assert_predicate libexec/"resources/images/icon.png", :file?
    electron = libexec/"Goose"
    assert_equal electron.realpath, (bin/"goose-desktop").realpath
    # ldd on the launcher symlink can resolve $ORIGIN relative to bin.
    refute_match "not found", shell_output("ldd #{electron}")
    assert_match version.to_s, shell_output("#{libexec}/resources/bin/goose --version")
  end
end
