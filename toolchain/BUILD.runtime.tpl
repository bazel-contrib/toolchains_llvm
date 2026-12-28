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

load("@toolchains_llvm//toolchain/internal:libcxx_modules.bzl", "libcxx_modules")

package(default_visibility = ["//visibility:public"])

libcxx_modules(cache = %{cache_libcxx_modules})

# Only target libraries and C++ headers. Clang's resource headers are
# supplied by the execution compiler even when versions differ.
filegroup(
    name = "include",
    srcs = glob(["include/**"]),
)

filegroup(
    name = "cxx_builtin_include",
    srcs = ["include/c++"] + glob(
        ["include/sanitizer"],
        allow_empty = True,
        exclude_directories = 0,
    ),
)

filegroup(
    name = "extra_config_site",
    srcs = glob(["include/*/c++/v1/__config_site"]),
)

filegroup(
    name = "lib",
    srcs = glob(["lib/**"]),
)

alias(
    name = "lib_legacy",
    actual = ":lib",
)
