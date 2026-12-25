class SmolvmLibkrunfw < Formula
  desc "Linux guest kernel firmware for smolvm's libkrun"
  homepage "https://github.com/smol-machines/libkrunfw"
  url "https://github.com/smol-machines/libkrunfw/archive/0183e7ed19c0da6c6814ff293ec257611fdb45d9.tar.gz"
  version "5.5.0"
  sha256 "63a5485016fca61d66880ede783a71b9c4d466f04e7537dfbe94b2c1bb5a568f"
  license all_of: ["LGPL-2.1-only", "GPL-2.0-only"]

  revision 2

  bottle do
    root_url "https://github.com/samhclark/homebrew-redist/releases/download/smolvm-libkrunfw-5.5.0_2"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_tahoe:  "e0e283f77020dbbc8087ec110f301a5bbac93dcce95957e9f78df3db6f1ed59c"
    sha256 cellar: :any_skip_relocation, arm64_linux:  "6ca47c39d70bc1cf930f8326ef64459c16718e96f091c31c42f504cb8593be8b"
    sha256 cellar: :any_skip_relocation, x86_64_linux: "4d277e339ebd767c761339ff2bd1fa167ec3a375521324bec05e630a0287d587"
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
    depends_on "gnu-sed" => :build
    depends_on "make" => :build
    depends_on arch: :arm64

    resource "musl" do
      url "https://sources.buildroot.net/musl/musl-1.2.5.tar.gz"
      mirror "https://musl.libc.org/releases/musl-1.2.5.tar.gz"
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
    url "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.18.67.tar.xz"
    sha256 "5101aecb9198c8153f6915b5f5186333b8e5f01b7f19ae465f39c14dc3a0a54c"
  end

  resource "pyelftools" do
    url "https://files.pythonhosted.org/packages/b9/ab/33968940b2deb3d92f5b146bc6d4009a5f95d1d06c148ea2f9ee965071af/pyelftools-0.32.tar.gz"
    sha256 "6de90ee7b8263e740c8715a925382d4099b354f29ac48ea40d840cf7aa14ace5"
  end

  def install
    if OS.mac?
      musl = buildpath/"musl"
      resource("musl").stage musl

      pyelftools = buildpath/"pyelftools"
      resource("pyelftools").stage pyelftools
      ENV["PYTHONPATH"] = pyelftools

      linux_kernel = buildpath/"linux-6.18.67"
      system "tar", "-xf", resource("linux-kernel").cached_download

      patch = formula_opt_bin("gpatch")/"gpatch"
      Dir["patches/0*.patch"].each do |kernel_patch|
        system patch, "-p1", "-d", linux_kernel, "-i", buildpath/kernel_patch
      end

      file2alias = linux_kernel/"scripts/mod/file2alias.c"
      inreplace file2alias,
                "typedef struct {\n\t__u8 b[16];\n} uuid_t;",
                "#ifndef __APPLE__\ntypedef struct {\n\t__u8 b[16];\n} uuid_t;\n#endif"
      inreplace file2alias, "uuid->b[", "(*uuid)["

      cp "config-libkrunfw_aarch64", linux_kernel/".config"

      host_include = buildpath/"host-include"
      host_include.mkpath
      (host_include/"byteswap.h").write <<~C
        #pragma once
        #define bswap_16(x) __builtin_bswap16(x)
        #define bswap_32(x) __builtin_bswap32(x)
        #define bswap_64(x) __builtin_bswap64(x)
      C
      # The arm64 KVM relocation generator runs on the macOS host.
      (host_include/"endian.h").write <<~C
        #pragma once
        #include <libkern/OSByteOrder.h>
        #define le16toh(x) OSSwapLittleToHostInt16(x)
        #define le32toh(x) OSSwapLittleToHostInt32(x)
        #define le64toh(x) OSSwapLittleToHostInt64(x)
        #define be16toh(x) OSSwapBigToHostInt16(x)
        #define be32toh(x) OSSwapBigToHostInt32(x)
        #define be64toh(x) OSSwapBigToHostInt64(x)
      C
      cp musl/"include/elf.h", host_include/"elf.h"

      ENV.prepend_path "PATH", formula_opt_bin("aarch64-elf-binutils")
      ENV.prepend_path "PATH", formula_opt_bin("aarch64-elf-gcc")
      ENV.prepend_path "PATH", formula_opt_bin("bison")
      ENV.prepend_path "PATH", formula_opt_bin("flex")
      # Kbuild uses GNU sed to strip NUL padding from modules.builtin.modinfo.
      ENV.prepend_path "PATH", formula_opt_libexec("gnu-sed")/"gnubin"

      kernel_host_cflags = "-I#{host_include}"
      kernel_make = [
        formula_opt_bin("make")/"gmake",
        "-C", linux_kernel,
        "-j#{ENV.make_jobs}",
        "ARCH=arm64",
        "CROSS_COMPILE=aarch64-elf-",
        "HOSTCC=#{DevelopmentTools.locate(DevelopmentTools.default_compiler)}",
        "HOSTCFLAGS=#{kernel_host_cflags}",
        "KBUILD_BUILD_TIMESTAMP=Mon Jun  1 16:28:39 CEST 2026",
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
    else
      pyelftools = buildpath/"pyelftools"
      resource("pyelftools").stage pyelftools
      kernel_tarball = buildpath/"tarballs/linux-6.18.67.tar.xz"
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
end
