class SmolvmLibkrunfw < Formula
  desc "Linux guest kernel firmware for smolvm's libkrun"
  homepage "https://github.com/smol-machines/libkrunfw"
  url "https://github.com/smol-machines/libkrunfw/archive/392573f22f46bb1f2c864476ba3764170fe29507.tar.gz"
  version "5.5.0"
  sha256 "0b1c9cb0e4c01dc9bcdf3c9cec8e32f551e8cc5532d1a086336ffbddb69efbc6"
  license all_of: ["LGPL-2.1-only", "GPL-2.0-only"]

  bottle do
    root_url "https://github.com/samhclark/homebrew-redist/releases/download/smolvm-libkrunfw-5.5.0"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_tahoe:  "058f0f3c0431c589bbcadc2584d7a551e12059a7f636a192e67d6af8ecb43191"
    sha256 cellar: :any_skip_relocation, arm64_linux:  "da50024794fe9ef3ac248540a5a73161d34614317ba0771151fe61f33e3bd3f6"
    sha256 cellar: :any_skip_relocation, x86_64_linux: "5cfe48496379cf33860e05c42bd1f137ededd4f2e4c0b97c340fdaf7186d111d"
  end

  depends_on "bc" => :build
  depends_on "bison" => :build
  depends_on "cpio" => :build
  depends_on "flex" => :build
  depends_on "gpatch" => :build
  depends_on "python@3.14" => :build
  depends_on "xz" => :build

  on_macos do
    depends_on "aarch64-elf-binutils" => :build
    depends_on "aarch64-elf-gcc" => :build
    depends_on "make" => :build
    depends_on arch: :arm64

    resource "musl" do
      url "https://musl.libc.org/releases/musl-1.2.5.tar.gz"
      sha256 "a9a118bbe84d8764da0ea0d28b3ab3fae8477fc7e4085d90102b8596fc7c75e4"
    end
  end

  on_linux do
    depends_on "elfutils" => :build
    depends_on "openssl@3" => :build
    depends_on "pkgconf" => :build
    depends_on "zlib-ng-compat" => :build
    depends_on "zstd" => :build
  end

  preserve_rpath

  resource "linux-kernel" do
    url "https://github.com/gregkh/linux/archive/refs/tags/v6.12.91.tar.gz"
    sha256 "fbfc5216bcf5b17ea6dd2a07608b589e15e6895e38252291ae23221b64336729"
  end

  resource "pyelftools" do
    url "https://files.pythonhosted.org/packages/b9/ab/33968940b2deb3d92f5b146bc6d4009a5f95d1d06c148ea2f9ee965071af/pyelftools-0.32.tar.gz"
    sha256 "6de90ee7b8263e740c8715a925382d4099b354f29ac48ea40d840cf7aa14ace5"
  end

  def install
    if OS.mac?
      install_macos
    else
      install_linux
    end
  end

  test do
    require "fiddle"

    if OS.mac?
      libkrunfw = lib/"libkrunfw.5.dylib"
      assert_equal "@rpath/libkrunfw.5.dylib", MachO.open(libkrunfw).dylib_id
      system "codesign", "--verify", libkrunfw
    else
      libkrunfw = lib/"libkrunfw.so.5"
      versioned_library = lib/"libkrunfw.so.#{version}"
      assert_path_exists versioned_library
      assert_predicate libkrunfw, :symlink?
      assert_equal versioned_library.realpath, libkrunfw.realpath
    end

    get_version = Fiddle::Function.new(Fiddle.dlopen(libkrunfw)["krunfw_get_version"], [], Fiddle::TYPE_INT)
    assert_equal 5, get_version.call
  end

  private

  def install_macos
    musl = buildpath/"musl"
    resource("musl").stage musl

    pyelftools = buildpath/"pyelftools"
    resource("pyelftools").stage pyelftools
    ENV["PYTHONPATH"] = pyelftools

    linux_kernel = buildpath/"linux-6.12.91"
    system "tar", "-xf", resource("linux-kernel").cached_download
    apply_kernel_patches(linux_kernel)
    patch_kernel_host_tools(linux_kernel)
    cp "config-libkrunfw_aarch64", linux_kernel/".config"

    host_include = buildpath/"host-include"
    host_include.mkpath
    (host_include/"byteswap.h").write <<~C
      #pragma once
      #define bswap_16(x) __builtin_bswap16(x)
      #define bswap_32(x) __builtin_bswap32(x)
      #define bswap_64(x) __builtin_bswap64(x)
    C
    cp musl/"include/elf.h", host_include/"elf.h"

    ENV.prepend_path "PATH", formula_opt_bin("aarch64-elf-binutils")
    ENV.prepend_path "PATH", formula_opt_bin("aarch64-elf-gcc")
    ENV.prepend_path "PATH", formula_opt_bin("bison")
    ENV.prepend_path "PATH", formula_opt_bin("flex")

    kernel_host_cflags = "-I#{host_include}"
    kernel_make = [
      formula_opt_bin("make")/"gmake",
      "-C", linux_kernel,
      "-j#{ENV.make_jobs}",
      "ARCH=arm64",
      "CROSS_COMPILE=aarch64-elf-",
      "HOSTCC=#{DevelopmentTools.locate(DevelopmentTools.default_compiler)}",
      "HOSTCFLAGS=#{kernel_host_cflags}",
      "KBUILD_BUILD_TIMESTAMP=#{build_timestamp}",
      "KBUILD_BUILD_USER=root",
      "KBUILD_BUILD_HOST=libkrunfw"
    ]

    system(*kernel_make, "olddefconfig")
    system(*kernel_make, "Image")

    system "python3", "bin2cbundle.py", "--os", "Darwin", "-t", "Image",
                      linux_kernel/"arch/arm64/boot/Image", "kernel.c"

    libkrunfw = buildpath/"libkrunfw.5.dylib"
    system ENV.cc, "-dynamiclib", "-fPIC", "-O2", "-DABI_VERSION=5",
                   "-Wl,-install_name,@rpath/libkrunfw.5.dylib",
                   "-o", libkrunfw, "kernel.c"
    system "codesign", "--force", "--sign", "-", libkrunfw

    lib.install libkrunfw
    lib.install_symlink "libkrunfw.5.dylib" => "libkrunfw.dylib"
  end

  def install_linux
    pyelftools = buildpath/"pyelftools"
    resource("pyelftools").stage pyelftools
    inreplace "Makefile",
              "KERNEL_TARBALL = tarballs/$(KERNEL_VERSION).tar.xz",
              "KERNEL_TARBALL = tarballs/$(KERNEL_VERSION).tar.gz"

    if Hardware::CPU.intel?
      inreplace "config-libkrunfw_x86_64",
                "# CONFIG_DRM is not set",
                "CONFIG_DRM=y\nCONFIG_DRM_VIRTIO_GPU=y"
    end

    kernel_tarball = buildpath/"tarballs/linux-6.12.91.tar.gz"
    kernel_tarball.dirname.mkpath
    cp resource("linux-kernel").cached_download, kernel_tarball

    ENV["PYTHONPATH"] = pyelftools
    guest_arch = Hardware::CPU.arm? ? "aarch64" : "x86_64"
    kernel_path = ENV["PATH"].split(File::PATH_SEPARATOR)
                             .reject { |entry| entry == Superenv.shims_path.to_s }
                             .join(File::PATH_SEPARATOR)
    kernel_library_path = [formula_opt_lib("elfutils"), ENV["LD_LIBRARY_PATH"]]
                          .compact
                          .join(File::PATH_SEPARATOR)
    cc = DevelopmentTools.locate(DevelopmentTools.default_compiler)
    with_env(PATH: kernel_path, LD_LIBRARY_PATH: kernel_library_path, CC: cc, HOSTCC: cc) do
      system "make", "-j#{ENV.make_jobs}", "GUESTARCH=#{guest_arch}"
    end

    versioned_library = "libkrunfw.so.#{version}"
    lib.install buildpath/versioned_library
    lib.install_symlink versioned_library => "libkrunfw.so.5"
    lib.install_symlink "libkrunfw.so.5" => "libkrunfw.so"
  end

  def apply_kernel_patches(linux_kernel)
    patch = formula_opt_bin("gpatch")/"gpatch"
    Dir["patches/0*.patch"].each do |kernel_patch|
      system patch, "-p1", "-d", linux_kernel, "-i", buildpath/kernel_patch
    end
  end

  def patch_kernel_host_tools(linux_kernel)
    file2alias = linux_kernel/"scripts/mod/file2alias.c"
    inreplace file2alias,
              "typedef struct {\n\t__u8 b[16];\n} uuid_t;",
              "#ifndef __APPLE__\ntypedef struct {\n\t__u8 b[16];\n} uuid_t;\n#endif"
    inreplace file2alias, "uuid->b[", "(*uuid)["
  end

  def build_timestamp
    "Mon Jun  1 16:28:39 CEST 2026"
  end
end
