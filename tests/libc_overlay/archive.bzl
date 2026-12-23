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

"""Extract only the LLVM libc overlay from a pinned Debian package."""

def _overlay_impl(rctx):
    rctx.download_and_extract(
        url = "https://deb.debian.org/debian/pool/main/l/llvm-toolchain-19/libllvmlibc-19-dev_19.1.7-3+b1_{}.deb".format(rctx.attr.arch),
        sha256 = rctx.attr.sha256,
    )
    rctx.extract("data.tar.xz")
    rctx.file("BUILD.bazel", 'exports_files(["usr/lib/llvm-19/lib/libllvmlibc.a"])\n')

overlay = repository_rule(
    implementation = _overlay_impl,
    attrs = {
        "arch": attr.string(mandatory = True, values = ["amd64", "arm64"]),
        "sha256": attr.string(mandatory = True),
    },
)
