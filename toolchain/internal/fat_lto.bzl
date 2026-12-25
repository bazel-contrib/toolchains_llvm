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

"""Opt-in Linux FatLTO compilation, release links and native test links."""

load("@rules_cc//cc/toolchains:args.bzl", "cc_args")
load("@rules_cc//cc/toolchains:feature.bzl", "cc_feature")
load("@rules_cc//cc/toolchains:feature_constraint.bzl", "cc_feature_constraint")

_COMPILE_FLAGS = ["-flto=full", "-ffat-lto-objects"]
_FINAL_LINKS = [
    "@rules_cc//cc/toolchains/actions:cpp_link_executable",
    "@rules_cc//cc/toolchains/actions:cpp_link_dynamic_library",
    "@rules_cc//cc/toolchains/actions:cpp_link_nodeps_dynamic_library",
]

def _requested(setting, labels):
    return select({
        str(Label("//toolchain/config:use_" + setting)): labels,
        "//conditions:default": [],
    })

def fat_lto_features(name, *, mold, llvmgold, lld, linux, llvm_major):
    """Declare the optional features and their sandboxed linker inputs."""
    files = name + "_fat_lto_linker_files"
    if not linux:
        native.filegroup(name = files, srcs = [])
        return []

    # Preserve Bazel's existing indexing, backend and final link protocol.
    cc_feature_constraint(
        name = name + "_without_thin_lto",
        none_of = ["@rules_cc//cc/toolchains/args/thin_lto:feature"],
    )
    without_thin_lto = [":" + name + "_without_thin_lto"]
    cc_args(
        name = name + "_test_mold_args",
        actions = ["@rules_cc//cc/toolchains/actions:cpp_link_executable"],
        args = ["--ld-path={mold}", "-Wl,--no-fat-lto-objects"],
        format = {"mold": mold},
        requires_any_of = without_thin_lto,
        requires_true = "@rules_cc//cc/toolchains/variables:is_cc_test",
    )
    cc_feature(
        name = name + "_test_link_mold",
        feature_name = "test_link_mold",
        args = [":" + name + "_test_mold_args"],
    )
    features = _requested("test_link_mold", [":" + name + "_test_link_mold"])
    inputs = _requested("test_link_mold", [mold])
    if llvm_major >= 18:
        cc_args(
            name = name + "_fat_compile_args",
            actions = [
                "@rules_cc//cc/toolchains/actions:c_compile",
                "@rules_cc//cc/toolchains/actions:cpp_compile",
            ],
            args = _COMPILE_FLAGS,
            requires_any_of = without_thin_lto,
        )
        cc_feature(
            name = name + "_fat_objects",
            feature_name = "fat_lto_objects",
            args = [":" + name + "_fat_compile_args"],
        )

        # Request full LTO from the final linker only. With mold, pass the
        # selected plugin directly so Clang never infers a second LLVMgold.so
        # relative to its installation (minimal distributions omit it).
        if llvmgold:
            release_args = [
                "--ld-path={mold}",
                "-Xlinker",
                "--plugin={llvmgold}",
                "-Wl,--fat-lto-objects",
            ]

            # cc_args.format requires a rule target even for a source file.
            native.filegroup(name = name + "_llvmgold", srcs = [llvmgold])
            substitutions = {"mold": mold, "llvmgold": ":" + name + "_llvmgold"}
            native.filegroup(name = name + "_gold_inputs", srcs = [mold, llvmgold])
            inputs = inputs + _requested("fat_lto_objects", [":" + name + "_gold_inputs"])
        else:
            release_args = ["--ld-path=" + lld] + _COMPILE_FLAGS
            substitutions = {}
        cc_args(
            name = name + "_fat_link_args",
            actions = _FINAL_LINKS,
            args = release_args,
            format = substitutions,
            requires_any_of = without_thin_lto,
            requires_false = "@rules_cc//cc/toolchains/variables:is_cc_test",
        )
        cc_feature(
            name = name + "_fat_link",
            feature_name = "fat_lto_link",
            args = [":" + name + "_fat_link_args"],
            requires_any_of = [":" + name + "_fat_objects"],
        )
        features = features + _requested("fat_lto_objects", [":" + name + "_fat_objects", ":" + name + "_fat_link"])

    native.filegroup(name = files, srcs = inputs)
    return features
