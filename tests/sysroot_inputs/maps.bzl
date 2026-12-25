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

"""Exercise the same module-map inputs as a generated toolchain."""

load("@toolchains_llvm//toolchain/internal:system_module_map.bzl", "system_module_map")

def sysroot_map(name, sysroot):
    root = Label(sysroot)
    system_module_map(
        name = name,
        cxx_builtin_include_directories = ["%sysroot%/usr/include"],
        cxx_builtin_include_files = ":empty",
        sysroot_files = root,
        sysroot_path = root.workspace_root + "/" + root.package + "/",
    )
