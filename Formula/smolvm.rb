class Smolvm < Formula
  desc "OCI-native microVM runtime for hardware-isolated local execution"
  homepage "https://github.com/smol-machines/smolvm"
  url "https://github.com/smol-machines/smolvm/archive/refs/tags/v1.39.6.tar.gz"
  sha256 "b0558b4c1537c483b952052aee18daec0e61b5d8e2de36b51ac1d305465bad3e"
  license all_of: ["Apache-2.0", "LGPL-2.1-only", "GPL-2.0-only"]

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
    url "https://github.com/smol-machines/libkrun/archive/dab2fe91519a3f671bca821f9327b08da1d06e20.tar.gz"
    sha256 "084bf62fda5cdb00b766f0c01d23bdc4e0eb270d7ecbc05f4a1fde46a88df7d5"
  end

  resource "runtime" do
    on_macos do
      # The macOS host uses an arm64 Linux guest rootfs.
      url "https://github.com/smol-machines/smolvm/releases/download/v1.39.6/smolvm-1.39.6-linux-arm64.tar.gz"
      sha256 "672cbfa0c801da9568b3667eb30485e27730e6b91f68002d0f46e4307287d16a"
    end
    on_linux do
      on_arm do
        url "https://github.com/smol-machines/smolvm/releases/download/v1.39.6/smolvm-1.39.6-linux-arm64.tar.gz"
        sha256 "672cbfa0c801da9568b3667eb30485e27730e6b91f68002d0f46e4307287d16a"
      end
      on_intel do
        url "https://github.com/smol-machines/smolvm/releases/download/v1.39.6/smolvm-1.39.6-linux-x86_64.tar.gz"
        sha256 "1beaa000e05163f2f4b17740f09ecd4108f39c367f99920838ea2411157c0572"
      end
    end
  end

  def install
    resource_root = buildpath.parent
    resource("libkrun").stage resource_root/"libkrun"
    resource("runtime").stage resource_root/"runtime"

    # This libkrun commit added krun-vmm dependencies without updating the lockfile.
    # Both versions are already pinned in the lockfile.
    inreplace resource_root/"libkrun/Cargo.lock",
              %Q(\n "serde_json",\n "tdx",\n "vm-memory",),
              %Q(\n "serde_json",\n "sha2",\n "tdx",\n "tempfile",\n "vm-memory",)

    libdir = libexec/"lib"
    libdir.mkpath
    init_krun = build_init
    build_libkrun(init_krun, libdir)

    if OS.linux?
      install_linux_gpu_runtime(libdir)
      install_linux_libkrunfw(libdir)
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
      require "fiddle"
      libkrun = Fiddle.dlopen(libexec/"lib/libkrun.so")
      has_feature = Fiddle::Function.new(
        libkrun["krun_has_feature"],
        [Fiddle::TYPE_LONG_LONG],
        Fiddle::TYPE_INT,
      )
      assert_equal 1, has_feature.call(2) # KRUN_FEATURE_GPU
      assert_equal 1, has_feature.call(4) # KRUN_FEATURE_INPUT
    else
      libkrunfw = libexec/"lib/libkrunfw.5.dylib"
      assert_predicate libkrunfw, :symlink?
      assert_equal (formula_opt_lib("smolvm-libkrunfw")/"libkrunfw.5.dylib").realpath,
                 libkrunfw.realpath
      assert_equal "@rpath/libkrunfw.5.dylib", MachO.open(libkrunfw).dylib_id
      system "codesign", "--verify", libkrunfw
    end
  end

  private

  def build_init
    libkrun = buildpath.parent/"libkrun"
    rust_target = Hardware::CPU.arm? ? "aarch64-unknown-linux-musl" : "x86_64-unknown-linux-musl"
    zig_target = Hardware::CPU.arm? ? "aarch64-linux-musl" : "x86_64-linux-musl"
    linker = buildpath.parent/"zig-cc"
    # Rust names the C runtime startup objects for the linker to resolve, but
    # Homebrew's Rust ships no musl self-contained objects; drop them so Zig
    # provides its own. x86_64 links static-PIE (rcrt1.o, crtbeginS.o) while
    # aarch64 links non-PIE (crt1.o, crtbegin.o), so filter both spellings.
    linker.write <<~SH
      #!/bin/sh
      set -eu
      for arg do
        case "$arg" in
          crt1.o|rcrt1.o|crti.o|crtn.o|crtbegin.o|crtbeginS.o|crtend.o|crtendS.o|-nostartfiles) ;;
          *) set -- "$@" "$arg" ;;
        esac
        shift
      done
      exec "#{formula_opt_bin("zig")}/zig" cc -target "#{zig_target}" "$@"
    SH
    chmod 0755, linker

    target_dir = buildpath.parent/"libkrun-init-target"
    linker_env = "CARGO_TARGET_#{rust_target.upcase.tr("-", "_")}_LINKER"
    ENV["ZIG_GLOBAL_CACHE_DIR"] = buildpath.parent/"zig-global-cache"
    ENV["ZIG_LOCAL_CACHE_DIR"] = buildpath.parent/"zig-local-cache"
    # The VMM exposes a baseline guest CPU even when Homebrew tunes for the host.
    with_env("HOMEBREW_RUSTFLAGS" => nil, "RUSTC_BOOTSTRAP" => "1", linker_env => linker) do
      cd libkrun do
        system "cargo", "build", "--release", "--locked", "-Z", "build-std=std,panic_abort",
                        "--target", rust_target, "--target-dir", target_dir, "-p", "krun-init"
      end
    end

    init_krun = target_dir/rust_target/"release/krun-init"
    init_description = Utils.safe_popen_read("file", "-b", init_krun)
    valid_init = init_description.include?("ELF") && init_description.include?("statically linked")
    raise "krun-init must be a static Linux executable: #{init_description}" unless valid_init

    init_krun
  end

  def build_libkrun(init_krun, libdir)
    libkrun = buildpath.parent/"libkrun"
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
      cd libkrun do
        system "cargo", "build", "--release", "--locked", "-p", "libkrun", "--features", features
      end
    end

    if OS.mac?
      libdir.install libkrun/"target/release/libkrun.dylib"
    else
      libdir.install libkrun/"target/release/libkrun.so"
      libdir.install_symlink "libkrun.so" => "libkrun.so.2"
    end
  end

  def install_linux_gpu_runtime(libdir)
    virglrenderer = Formula["smolvm-virglrenderer"]
    libdir.install_symlink formula_opt_lib("bzip2")/"libbz2.so.1.0"
    libdir.install_symlink formula_opt_lib("libepoxy")/"libepoxy.so.0"
    libdir.install_symlink virglrenderer.opt_lib/"libvirglrenderer.so.1"
    libdir.install_symlink virglrenderer.opt_libexec/"virgl_render_server"
  end

  def install_linux_libkrunfw(libdir)
    libkrunfw = Formula["smolvm-libkrunfw"]
    versioned_library = "libkrunfw.so.#{libkrunfw.version}"
    libdir.install_symlink libkrunfw.opt_lib/versioned_library
    libdir.install_symlink versioned_library => "libkrunfw.so.5"
    libdir.install_symlink "libkrunfw.so.5" => "libkrunfw.so"
  end

  def create_disk_template(filename, label, virtual_size_gib)
    template = libexec/filename
    File.open(template, "wb") { |file| file.truncate(512 * 1024 * 1024) }
    system Formula["e2fsprogs"].opt_sbin/"mkfs.ext4", "-F", "-q", "-m", "0", "-L", label, template
    File.open(template, "ab") { |file| file.truncate(virtual_size_gib * 1024 * 1024 * 1024) }
  end
end
