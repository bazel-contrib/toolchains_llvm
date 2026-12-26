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

"""Pinned Darwin configuration while migrating to rule-based toolchains.

rules_cc 0.2.30 removed Darwin support from its private Unix configuration
rule (bazelbuild/rules_cc#1010). Keep the last working definition for Darwin
only. Its imports use the consumer's current rules_cc/apple_support providers;
this does not introduce a second rules_cc module or replace its other rules.
MODULE.bazel registers this repository for Bzlmod consumers.
"""

def _impl(rctx):
    rctx.download(
        url = "https://raw.githubusercontent.com/bazelbuild/rules_cc/f35587948087313d43abb236e60deb3aa396a450/cc/private/toolchain/unix_cc_toolchain_config.bzl",
        sha256 = "c9314a55a44818b9675daa813e524fedec61997f800c74cc94137f309dbe2e00",
        output = "unix_cc_toolchain_config.bzl",
    )

    # Backport rules_cc's coverage filter to the last Darwin-capable config.
    # Leave link instrumentation and legacy Bazel behavior intact.
    rctx.patch(rctx.attr._coverage_patch)

    # objc_library resolves the C++ toolchain for .m and .mm sources.
    rctx.patch(rctx.attr._objc_patch)
    rctx.file("BUILD.bazel", 'exports_files(["unix_cc_toolchain_config.bzl"])\n')
    if hasattr(rctx, "repo_metadata"):
        return rctx.repo_metadata(reproducible = True)
    return None

darwin_config_repository = repository_rule(
    implementation = _impl,
    attrs = {
        "_coverage_patch": attr.label(default = "//toolchain:darwin_coverage.patch"),
        "_objc_patch": attr.label(default = "//toolchain:darwin_objc.patch"),
    },
)
