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

"""C++23 standard library interfaces from the standalone runtime archive."""

load("@bazel_features//:features.bzl", "bazel_features")
load("@rules_cc//cc:defs.bzl", "cc_library")

def libcxx_modules(cache):
    """Build each interface with the consuming toolchain and language options."""
    if not bazel_features.cc.cc_toolchain_has_generate_modmap:
        return
    if not native.glob(["share/libc++/v1/std.cppm"], allow_empty = True):
        return

    for module in ["std", "std.compat"]:
        path = "share/libc++/v1/" + module
        cc_library(
            name = module.replace(".", "_"),
            module_interfaces = [path + ".cppm"],
            # Permit target-local use in projects that rely on Clang module
            # maps for layering_check throughout the rest of the graph.
            features = ["cpp_modules", "-layering_check"],
            textual_hdrs = native.glob([path + "/*.inc"]),
            # glibc's fortified printf overloads have internal linkage and
            # cannot be exported. Limit this workaround to these interfaces.
            copts = ["-U_FORTIFY_SOURCE", "-Wno-reserved-module-identifier"],
            tags = ["manual"] + ([] if cache else ["no-cache"]),
            deps = [":std"] if module == "std.compat" else [],
        )
