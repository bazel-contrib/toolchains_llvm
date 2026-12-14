# Copyright 2026 The Bazel Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Pinned prebuilt musl sysroots and LLVM runtimes for integration tests only."""

_PACKAGES = {
    "musl-1.2.5-r13": {
        "x86_64": "359890bc7c4dc5fee7a85192de60a471c987e4664767288578beca60a44db2c8",
        "aarch64": "d616c430bcbe0bf452b7f6ea2669f2cad14e85644a7599f4f495115d021742ef",
    },
    "musl-dev-1.2.5-r13": {
        "x86_64": "2ca496dd68c0b340b50cf9940bc2f3312eac8b56ec2d3284a621be6f0c09ffb1",
        "aarch64": "9d100736f645f15c01da723c9bafd8a843ae847ef4334aa4c0f53405dcfa4dff",
    },
    "libc++-dev-20.1.8-r0": {
        "x86_64": "ca3688da24662d4746e7072e9f9aa4a1bc6e842bba9cfcf25408840da3b7e8c9",
        "aarch64": "cc8122215fd85ddc1a700fd0e93359c37763a5375efbe6f5c31b13bddc8602a4",
    },
    "libc++-static-20.1.8-r0": {
        "x86_64": "3ddc9ae0fcaf704a63c32a8a7e7e5d7a69e5d1639ebe3b52e73af9633aced5f1",
        "aarch64": "94a120bddd1b8e82aaf075f187de0a335bfcbaf21cb4bc659d9f59a4f7c1fdaf",
    },
    "llvm-libunwind-static-20.1.8-r0": {
        "x86_64": "fe2af45b45a2d080dc62eff3e19dc008e189ef5be6f2ad5b4d609fb2ee5d4a29",
        "aarch64": "db006b241d3b889cb5e83cff0e3280696e0a96315573fc591064a8bfb8660f2d",
    },
    "compiler-rt-20.1.8-r0": {
        "x86_64": "814c1ed97c36569389337be6e56f225347281bc9c7bb4014d16514997b74e1c5",
        "aarch64": "9dd65d86b36b824202b4d5e6eec3da7b922f74adee585a6824c659669c8a6875",
    },
    "clang20-headers-20.1.8-r0": {
        "x86_64": "89f124bb164f04f2e95dfd4102f90ff8649da9e237d652f76f48f3d0648c7b8a",
        "aarch64": "e72234aca3be69f1262f54ed964e449a13a0cf500f892386f691b724b00eb945",
    },
}

def _musl_test_runtime_impl(rctx):
    arch = rctx.attr.arch
    tar = rctx.which("tar")
    if tar == None:
        fail("The musl integration fixture needs tar to unpack Alpine APK v2 packages")
    rctx.file("packages/.keep", "")
    for package, checksums in _PACKAGES.items():
        archive = package + ".apk"
        rctx.download(
            url = "https://dl-cdn.alpinelinux.org/alpine/v3.22/main/{}/{}".format(arch, archive),
            output = archive,
            sha256 = checksums[arch],
        )

        # APK v2 files concatenate signature, metadata and data tar streams.
        # --ignore-zeros reads beyond each stream's end markers on GNU/BSD tar.
        # Only unpack data; never install a package or execute its scripts.
        result = rctx.execute([tar, "--ignore-zeros", "-xzf", rctx.path(archive), "-C", rctx.path("packages")])
        if result.return_code:
            fail("Cannot unpack {}: {}".format(archive, result.stderr))

    triple = arch + "-unknown-linux-musl"
    for header in rctx.path("packages/usr/include/c++/v1").readdir():
        if header.basename != "__config_site":
            rctx.symlink(header, "include/c++/v1/" + header.basename)

    # Force use of the target-specific __config_site, not the exec archive's
    # header or a convenient generic copy. The C++ test asserts this marker.
    rctx.file(
        "include/{}/c++/v1/__config_site".format(triple),
        "#define TOOLCHAINS_LLVM_MUSL_TARGET_CONFIG 1\n" + rctx.read("packages/usr/include/c++/v1/__config_site"),
    )
    rctx.file("include/c++/v1/__config_site", "#error TOOLCHAINS_LLVM_WRONG_GENERIC_CONFIG_SITE\n")
    for library in ["libc++.a", "libc++abi.a", "libunwind.a"]:
        rctx.symlink("packages/usr/lib/" + library, "lib/{}/{}".format(triple, library))

    # A wrong generic-first search order must fail, not silently select an
    # incompatible runtime from another ABI in the same distribution.
    rctx.file("lib/libc++.a", "INPUT(TOOLCHAINS_LLVM_WRONG_GENERIC_LIBCXX)\n")
    rctx.symlink("packages/usr/lib/llvm20/lib/clang/20/include", "lib/clang/20/include")
    resource_lib = "packages/usr/lib/llvm20/lib/clang/20/lib/{}-alpine-linux-musl".format(arch)
    rctx.symlink(resource_lib, "lib/clang/20/lib/" + triple)
    rctx.symlink(resource_lib, "lib/clang/20/lib/linux")

    # The standard LLVM BUILD template also exposes a bin filegroup. This is
    # intentionally a runtime-only repo; the compiler comes from another root.
    rctx.file("bin/runtime-only.txt", "No execution tools are supplied by this test runtime root.\n")
    rctx.file("WORKSPACE", "")
    rctx.template("BUILD.bazel", rctx.attr._build_template, {"{LLVM_VERSION}": "20"})
    rctx.file("packages/BUILD.bazel", """
package(default_visibility = ["//visibility:public"])
filegroup(name = "sysroot", srcs = glob(["usr/**", "lib/**"]))
exports_files(["lib/ld-musl-{arch}.so.1"])
""".format(arch = arch))

musl_test_runtime = repository_rule(
    implementation = _musl_test_runtime_impl,
    attrs = {
        "arch": attr.string(mandatory = True, values = ["x86_64", "aarch64"]),
        "_build_template": attr.label(default = Label("@toolchains_llvm//toolchain:BUILD.llvm_repo.tpl")),
    },
)
