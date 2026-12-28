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

"""Assemble a GNU/Linux sysroot from individual Debian binary packages."""

load("@bazel_tools//tools/build_defs/repo:utils.bzl", "get_auth")

GLIBC_VERSIONS = ["2.28", "2.36", "2.39"]

def _packages(rctx):
    if rctx.attr.packages:
        return [([url], sha256) for url, sha256 in rctx.attr.packages.items()]

    # The runtime producer and the consuming toolchain use the same inputs.
    pins = json.decode(rctx.read(rctx.attr._pins))
    packages = pins[rctx.attr.glibc_version][rctx.attr.arch]
    return [(package["urls"], package["sha256"]) for package in packages]

def _glibc_sysroot_impl(rctx):
    for i, (urls, sha256) in enumerate(_packages(rctx)):
        if not sha256:
            fail("A SHA-256 is required for " + urls[0])

        # Extract only the data payload. Never execute package maintainer
        # scripts or require a host installation of dpkg.
        directory = "package-{}".format(i)
        rctx.download_and_extract(
            url = urls,
            output = directory,
            type = "deb",
            sha256 = sha256,
            auth = get_auth(rctx, urls),
        )
        payload = [p for p in rctx.path(directory).readdir() if p.basename.startswith("data.tar")]
        if len(payload) != 1:
            fail("Expected one data.tar payload in " + urls[0])
        rctx.extract(payload[0], output = "sysroot")
        rctx.delete(directory)

    # Merged-/usr distributions still refer to /lib and /lib64 from
    # libc.so linker scripts. Keep those lookups inside the sysroot.
    for lib in ["lib", "lib64"]:
        path = "sysroot/" + lib
        target = rctx.path("sysroot/usr/" + lib)
        if target.exists and not rctx.path(path).exists:
            rctx.symlink(target, path)

    triple = rctx.attr.arch + "-linux-gnu"

    # The development packages link to optional GCC runtimes and docs
    # outside this package set. Dangling inputs break Bazel's disk cache.
    if not rctx.attr.packages:
        directories = [rctx.path("sysroot/usr/share/doc")]
        directories.extend(rctx.path("sysroot/usr/lib/gcc/" + triple).readdir())
        for directory in directories:
            for entry in directory.readdir():
                if not entry.exists:
                    rctx.delete(entry)

    for path in [
        "usr/include/features.h",
        "usr/lib/{}/crt1.o".format(triple),
        "usr/lib/{}/libc.so".format(triple),
    ]:
        if not rctx.path("sysroot/" + path).exists:
            fail("Missing {} in glibc packages for {}".format(path, rctx.attr.arch))

    # Newer Debian packages install runtime libraries under /usr/lib.
    loader = {"x86_64": "ld-linux-x86-64.so.2", "aarch64": "ld-linux-aarch64.so.1"}[rctx.attr.arch]
    for filename in ["libc.so.6", loader]:
        if not any([rctx.path("sysroot/{}{}/{}".format(prefix, triple, filename)).exists for prefix in ["lib/", "usr/lib/"]]):
            fail("Missing {} in glibc packages for {}".format(filename, rctx.attr.arch))

    rctx.file("sysroot/BUILD.bazel", """filegroup(
    name = "sysroot",
    srcs = ["."],
    visibility = ["//visibility:public"],
)
""")
    if hasattr(rctx, "repo_metadata"):
        return rctx.repo_metadata(reproducible = True)
    return None

glibc_sysroot = repository_rule(
    implementation = _glibc_sysroot_impl,
    doc = "Assemble a glibc sysroot for llvm.sysroot from pinned Debian packages.",
    attrs = {
        "arch": attr.string(mandatory = True, values = ["x86_64", "aarch64"]),
        "glibc_version": attr.string(
            default = "2.36",
            values = GLIBC_VERSIONS,
            doc = "Target glibc version. Selects Debian 10 (2.28), Debian 12 (2.36) or Ubuntu 24.04 (2.39).",
        ),
        "_pins": attr.label(default = Label("//toolchain:glibc_packages.json")),
        "packages": attr.string_dict(
            doc = "Optional complete replacement set of Debian package URLs mapped to their SHA-256 digests. Overrides the built-in glibc_version selection.",
        ),
        "netrc": attr.string(),
        "auth_patterns": attr.string_dict(),
    },
)
