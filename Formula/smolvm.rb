class Smolvm < Formula
  desc "OCI-native microVM runtime for hardware-isolated local execution"
  homepage "https://github.com/smol-machines/smolvm"
  url "https://github.com/smol-machines/smolvm/archive/refs/tags/v1.45.1.tar.gz"
  sha256 "5a8e44505b24d075e1dd7e48905460ffa9855ac4d7e49acf2a004142d96d1846"
  license all_of: ["Apache-2.0", "LGPL-2.1-only", "GPL-2.0-only"]

  bottle do
    root_url "https://github.com/samhclark/homebrew-redist/releases/download/smolvm-1.45.1"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_tahoe:  "65c980d2a08328912358c99e421516d6ca92a09f21fc58f68f8bd746551845fc"
    sha256 cellar: :any,                 arm64_linux:  "e1c13cae26a75a1f0e784a61bf0cbc4e5195d3d4d2a366499248b6c7dd9132df"
    sha256 cellar: :any,                 x86_64_linux: "14bc9de431dc57f9532bbe7ebe0eba5a717a252090f1b438bcda51fe8b385ed4"
  end

  depends_on "e2fsprogs" => :build
  depends_on "pkgconf" => :build
  depends_on "rust" => :build
  depends_on "zig" => :build

  on_macos do
    depends_on arch: :arm64
    depends_on "smolvm-libkrunfw"
  end

  on_linux do
    depends_on "llvm" => :build
    depends_on "bzip2"
    depends_on "libepoxy"
    depends_on "smolvm-libkrunfw"
    depends_on "smolvm-virglrenderer"
  end

  preserve_rpath

  resource "libkrun" do
    url "https://github.com/smol-machines/libkrun/archive/4cdfc890d574a202821d7ce79809ef55247ec479.tar.gz"
    sha256 "a2635ebc421b34165905801ba488ebbaacc1e87b5403d96d2553e596748e0c0c"
  end

  resource "runtime" do
    on_macos do
      # The macOS host uses an arm64 Linux guest rootfs.
      url "https://github.com/smol-machines/smolvm/releases/download/v1.45.1/smolvm-1.45.1-linux-arm64.tar.gz"
      sha256 "f8f453c5aebadf64f65b533ff0657cae81c5dcf41e998ee852d9720c2763491b"
    end
    on_linux do
      on_arm do
        url "https://github.com/smol-machines/smolvm/releases/download/v1.45.1/smolvm-1.45.1-linux-arm64.tar.gz"
        sha256 "f8f453c5aebadf64f65b533ff0657cae81c5dcf41e998ee852d9720c2763491b"
      end
      on_intel do
        url "https://github.com/smol-machines/smolvm/releases/download/v1.45.1/smolvm-1.45.1-linux-x86_64.tar.gz"
        sha256 "358ec05f60c112beecfa13fa715eaedb638c5f9c2556b18f9c1f417e84d76999"
      end
    end
  end

  def install
    resource_root = buildpath.parent
    resource("libkrun").stage resource_root/"libkrun"
    resource("runtime").stage resource_root/"runtime"

    # The pinned libkrun lockfile is missing two krun-vmm dev-dependency entries.
    # Both versions are already pinned in the lockfile.
    inreplace resource_root/"libkrun/Cargo.lock",
              %Q(\n "serde_json",\n "tdx",\n "vm-memory",),
              %Q(\n "serde_json",\n "sha2",\n "tdx",\n "tempfile",\n "vm-memory",)

    libdir = libexec/"lib"
    libdir.mkpath

    libkrun = buildpath.parent/"libkrun"
    rust_target = Hardware::CPU.arm? ? "aarch64-unknown-linux-musl" : "x86_64-unknown-linux-musl"
    zig_target = Hardware::CPU.arm? ? "aarch64-linux-musl" : "x86_64-linux-musl"
    linker = buildpath.parent/"zig-cc"
    # Rust names the C runtime startup objects for the linker to resolve, but
    # Homebrew's Rust ships no musl self-contained objects; drop them so Zig
    # provides its own. x86_64 links static-PIE (rcrt1.o, crtbeginS.o) while
    # aarch64 links non-PIE (crt1.o, crtbegin.o), so filter both spellings.
    # Zig also rejects Rust's aarch64 GNU linker flag for Cortex-A53 erratum 843419.
    linker.write <<~SH
      #!/bin/sh
      set -eu
      for arg do
        case "$arg" in
          crt1.o|rcrt1.o|crti.o|crtn.o|crtbegin.o|crtbeginS.o|crtend.o|crtendS.o|-nostartfiles) ;;
          -Wl,--fix-cortex-a53-843419) ;;
          *) set -- "$@" "$arg" ;;
        esac
        shift
      done
      exec "#{formula_opt_bin("zig")}/zig" cc -target "#{zig_target}" "$@"
    SH
    chmod 0755, linker

    target_dir = buildpath.parent/"libkrun-init-target"
    target_key = rust_target.upcase.tr("-", "_")
    linker_env = "CARGO_TARGET_#{target_key}_LINKER"
    ENV["ZIG_GLOBAL_CACHE_DIR"] = buildpath.parent/"zig-global-cache"
    ENV["ZIG_LOCAL_CACHE_DIR"] = buildpath.parent/"zig-local-cache"
    # The VMM exposes a baseline guest CPU even when Homebrew tunes for the host.
    with_env("HOMEBREW_RUSTFLAGS" => nil, "RUSTC_BOOTSTRAP" => "1", linker_env => linker) do
      build_krun_crate libkrun, "krun-init", "-Z", "build-std=std,panic_abort",
                       "--target", rust_target, "--target-dir", target_dir
    end

    init_krun = target_dir/rust_target/"release/krun-init"
    init_description = Utils.safe_popen_read("file", "-b", init_krun)
    valid_init = init_description.include?("ELF") && init_description.include?("statically linked")
    raise "krun-init must be a static Linux executable: #{init_description}" unless valid_init

    ENV["KRUN_INIT_BINARY_PATH"] = init_krun
    features = "blk,net"
    build_env = {}
    if OS.linux?
      virglrenderer = Formula["smolvm-virglrenderer"]
      ENV.prepend_path "PKG_CONFIG_PATH", virglrenderer.opt_lib/"pkgconfig"
      ENV.prepend_path "LIBRARY_PATH", virglrenderer.opt_lib
      build_env["LIBCLANG_PATH"] = formula_opt_lib("llvm")
      build_env["RUSTFLAGS"] = [ENV["RUSTFLAGS"], "-C relro-level=partial"].compact.join(" ")
      features += ",gpu,input"
    end

    with_env(build_env) do
      build_krun_crate libkrun, "libkrun", "--features", features
    end

    if OS.mac?
      libdir.install libkrun/"target/release/libkrun.dylib"
    else
      libdir.install libkrun/"target/release/libkrun.so"
      libdir.install_symlink "libkrun.so" => "libkrun.so.2"
    end

    if OS.linux?
      libdir.install_symlink formula_opt_lib("bzip2")/"libbz2.so.1.0"
      libdir.install_symlink formula_opt_lib("libepoxy")/"libepoxy.so.0"
      libdir.install_symlink virglrenderer.opt_lib/"libvirglrenderer.so.1"
      libdir.install_symlink virglrenderer.opt_libexec/"virgl_render_server"

      libkrunfw = Formula["smolvm-libkrunfw"]
      versioned_library = "libkrunfw.so.#{libkrunfw.version}"
      libdir.install_symlink libkrunfw.opt_lib/versioned_library
      libdir.install_symlink versioned_library => "libkrunfw.so.5"
      libdir.install_symlink "libkrunfw.so.5" => "libkrunfw.so"
    else
      libdir.install_symlink formula_opt_lib("smolvm-libkrunfw")/"libkrunfw.5.dylib"
      libdir.install_symlink "libkrunfw.5.dylib" => "libkrunfw.dylib"
      ENV["LIBKRUN_BUNDLE"] = libdir
    end

    main_root = resource_root/"main-install"
    system "cargo", "install", *std_cargo_args(root: main_root), "--bin", "smolvm"
    smolvm_bin = main_root/"bin/smolvm"
    if OS.mac?
      system "codesign", "--force", "--sign", "-", "--entitlements", "smolvm.entitlements",
                         smolvm_bin
    end

    libexec.install smolvm_bin => "smolvm-bin"
    libexec.install "scripts/smolvm-wrapper.sh" => "smolvm"
    system "tar", "-cpf", libexec/"agent-rootfs.tar",
                  "-C", resource_root/"runtime/agent-rootfs", "."
    chmod 0755, libexec/"smolvm"

    create_disk_template "storage-template.ext4", "smolvm", 20
    create_disk_template "overlay-template.ext4", "smolvm-overlay", 10

    bin.install_symlink libexec/"smolvm"
  end

  def caveats
    platform_notes = if OS.linux?
      <<~EOS
        libkrun is built with GPU support using the tap's virglrenderer package.
        libkrunfw and its Linux guest kernel are provided by the tap's
        smolvm-libkrunfw package, which is built from source and bottled
        separately.

        smolvm requires KVM to run guests:
          * /dev/kvm must exist
          * your user must be in the "kvm" group (or have read/write access)
      EOS
    else
      <<~EOS
        libkrunfw and its Linux guest kernel are provided by the tap's
        smolvm-libkrunfw package, which is built from source and bottled
        separately.
      EOS
    end

    <<~EOS
      The smolvm CLI and libkrun are built from source. The Alpine guest rootfs
      is bootstrapped from the matching upstream release because constructing it
      requires networked Alpine package installation during the build.

      #{platform_notes}
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/smolvm --version")
    assert_match "smolvm", shell_output("#{bin}/smolvm --help")
    assert_match "./usr/local/bin/smolvm-agent", shell_output("tar -tf #{libexec}/agent-rootfs.tar")
    assert_match "./sbin/init", shell_output("tar -tf #{libexec}/agent-rootfs.tar")
    require "fiddle"

    if OS.linux?
      assert_path_exists libexec/"lib/libepoxy.so.0"
      assert_path_exists libexec/"lib/libvirglrenderer.so.1"
      assert_predicate libexec/"lib/virgl_render_server", :executable?
      assert_predicate libexec/"lib/libkrun.so.2", :symlink?
      libkrunfw = libexec/"lib/libkrunfw.so.5"
      assert_predicate libkrunfw, :symlink?
      assert_equal (formula_opt_lib("smolvm-libkrunfw")/"libkrunfw.so.5").realpath,
                   libkrunfw.realpath

      ENV.prepend_path "LD_LIBRARY_PATH", libexec/"lib"
      libkrun = Fiddle.dlopen(libexec/"lib/libkrun.so")
      has_feature = Fiddle::Function.new(
        libkrun["krun_has_feature"],
        [Fiddle::TYPE_LONG_LONG],
        Fiddle::TYPE_INT,
      )
      assert_equal 1, has_feature.call(2) # KRUN_FEATURE_GPU
      assert_equal 1, has_feature.call(4) # KRUN_FEATURE_INPUT
    else
      system "codesign", "--verify", libexec/"smolvm-bin"
      libkrun = Fiddle.dlopen(libexec/"lib/libkrun.dylib")
      assert_operator libkrun["krun_create_ctx"], :>, 0

      libkrunfw = libexec/"lib/libkrunfw.5.dylib"
      assert_predicate libkrunfw, :symlink?
      assert_equal (formula_opt_lib("smolvm-libkrunfw")/"libkrunfw.5.dylib").realpath,
                 libkrunfw.realpath
      assert_equal "@rpath/libkrunfw.5.dylib", MachO.open(libkrunfw).dylib_id
      system "codesign", "--verify", libkrunfw
    end
  end

  private

  def build_krun_crate(source, package, *args)
    cd source do
      system "cargo", "build", "--release", "--locked", "-p", package, *args
    end
  end

  def create_disk_template(filename, label, virtual_size_gib)
    template = libexec/filename
    File.open(template, "wb") { |file| file.truncate(512 * 1024 * 1024) }
    system Formula["e2fsprogs"].opt_sbin/"mkfs.ext4", "-F", "-q", "-m", "0", "-L", label, template
    File.open(template, "ab") { |file| file.truncate(virtual_size_gib * 1024 * 1024 * 1024) }
  end
end
