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

"""List compiler versions available for automatic archive selection."""

load("@bazel_skylib//lib:shell.bzl", "shell")
load("//toolchain/internal:llvm_distributions.bzl", "available_llvm_versions")
load("//toolchain/internal:repo.bzl", "common_attrs")

def _llvm_versions_impl(rctx):
    data = json.encode(available_llvm_versions(rctx, native.bazel_version))
    rctx.file("versions.json", data + "\n", executable = False)
    rctx.file("list.sh", "#!/bin/sh\nprintf '%s\\n' " + shell.quote(data) + "\n")
    rctx.file(
        "BUILD.bazel",
        """load("{native_binary}", "native_binary")
exports_files(["versions.json"])
native_binary(name = "list", src = "list.sh", out = "list", visibility = ["//visibility:public"])
""".format(native_binary = Label("@bazel_skylib//rules:native_binary.bzl")),
    )

llvm_versions = repository_rule(
    implementation = _llvm_versions_impl,
    doc = "Expose an execution platform's automatically selectable LLVM compiler versions as JSON without downloading LLVM.",
    attrs = {name: common_attrs[name] for name in [
        "exec_arch",
        "exec_os",
        "extra_llvm_distribution_files",
        "extra_llvm_distributions",
        "llvm_version_allow_prereleases",
        "use_builtin_llvm_distributions",
    ]},
)
