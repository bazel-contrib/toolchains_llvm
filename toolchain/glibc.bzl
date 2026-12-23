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

# Debian 12. Each entry pairs a SHA-256 with a snapshot.debian.org file ID
# so removal from the main mirror does not invalidate existing builds.
_BOOKWORM = {
    "g/glibc/libc6-dev_2.36-9+deb12u14": {
        "amd64": (
            "0218fc2befcd784c1b0c6292c0a137ce89fad054efaa579ad083bee0f2c01aae",
            "d609b4707ac7cb95b042958e54fec4d78596ecfc",
        ),
        "arm64": (
            "8bc395bf2ee9939f1a6ae395f974cffdcf541d98f99adfe89ce7e4bef36d159e",
            "95000bbf7ff66aabc9a2d3f0ab027f39c894be96",
        ),
    },
    "g/glibc/libc6_2.36-9+deb12u14": {
        "amd64": (
            "ba4f88f73dbc3ae9055f3c20f4523bfdbaf1ad13ff95e258924f77d20b4fbedf",
            "c534c6c7f912b61ca26b7cf4082235a0343b8751",
        ),
        "arm64": (
            "01f4330719fd4f65580e16ea5a0527f372fca750e8f588d26deaf09f2d3b1cf4",
            "85af57bf1f9fa075163e51c99d9536154c21ab7e",
        ),
    },
    "g/gcc-12/libgcc-12-dev_12.2.0-14+deb12u1": {
        "amd64": (
            "d720259380a84f2ffc6fe516eff5cbe9c8a005138e8d6a5748747ba4b3404a82",
            "16fa57637c4dca6a640b7bba85eb3d9e89d76c1d",
        ),
        "arm64": (
            "c83d28b7c3397c25f15ae17783fce78716a3d7cd415940940cc2af8dc4db8d6d",
            "90351a16b0420f3cc1155052b40672d37e869acc",
        ),
    },
    "g/gcc-12/libgcc-s1_12.2.0-14+deb12u1": {
        "amd64": (
            "3016e62cb4b7cd8038822870601f5ed131befe942774d0f745622cc77d8a88f7",
            "c72798568b9086ecacf3d46e420c6d90b78ce50d",
        ),
        "arm64": (
            "576926b283613db80168ddf76380a3bd877602778cf0d226caa7bfbfa71eacf3",
            "6534755fbb89e7bd0ef86c53fce6f34b4f7bfbd4",
        ),
    },
    "g/gcc-12/libstdc++-12-dev_12.2.0-14+deb12u1": {
        "amd64": (
            "d28def6c23630432b57cb38a4c2fd67a79d4e0484027386ca6e8d6005c3d7a73",
            "952ddc294ed498f838936492fc5c54f1d462d268",
        ),
        "arm64": (
            "b74b18927037498c10c8c5dd7a0abe132b4d90188ca5d6e899a4f777c6d52a74",
            "f45817a3c76ebe420471c4d109b430e01f5462b1",
        ),
    },
    "g/gcc-12/libstdc++6_12.2.0-14+deb12u1": {
        "amd64": (
            "5cd3171216d4ab0fc911cfe9c35509bf2dd8f47761c43b7f6a4296701551a24d",
            "b1d2dc0cd7bcd57fa4b1ea6dd27a40384d45b937",
        ),
        "arm64": (
            "26e138c677a985775331373828a6c286c551ff397cb735d00e2383cb273d1cb2",
            "d0ab5371c1259b637436b4e61381e47385386650",
        ),
    },
    "l/linux/linux-libc-dev_6.1.176-1": {
        "amd64": (
            "8bb258735b9dffbb111da778ebdd024750878e435ffd9dfcadcb6762ede6b4cf",
            "c3fd80759d1d4960ded82b89e02c433664d72959",
        ),
        "arm64": (
            "eeca5ec13bed7206f8171fab9a48e84119dcc20cc79557f104628447a524ad10",
            "c528c4707fe2bdd73f1b66ed82d5eb62305508b6",
        ),
    },
}

def _packages(rctx):
    if rctx.attr.packages:
        return [([url], sha256) for url, sha256 in rctx.attr.packages.items()]

    arch = {"x86_64": "amd64", "aarch64": "arm64"}[rctx.attr.arch]
    packages = []
    for package, versions in _BOOKWORM.items():
        sha256, snapshot = versions[arch]
        packages.append(([
            "https://deb.debian.org/debian/pool/main/{}_{}.deb".format(package, arch),
            "https://snapshot.debian.org/file/" + snapshot,
        ], sha256))
    return packages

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

    triple = rctx.attr.arch + "-linux-gnu"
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
        "packages": attr.string_dict(
            doc = "Optional complete replacement set of Debian package URLs mapped to their SHA-256 digests. Defaults to Debian 12 glibc, Linux headers, libgcc and libstdc++.",
        ),
        "netrc": attr.string(),
        "auth_patterns": attr.string_dict(),
    },
)
