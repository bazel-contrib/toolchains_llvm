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

"""Independent native test linker and selective FatLTO features for Linux."""

load("@rules_cc//cc/toolchains:args.bzl", "cc_args")
load("@rules_cc//cc/toolchains:feature.bzl", "cc_feature")
load("@rules_cc//cc/toolchains:feature_constraint.bzl", "cc_feature_constraint")
load("@rules_cc//cc/toolchains/impl:documented_api.bzl", "cc_external_feature")

_COMPILE_FLAGS = ["-flto=full", "-ffat-lto-objects"]

# dynamic_link_test_srcs also links a nodeps shared library without setting
# is_cc_test. Only final executables and full shared library links opt in.
_FINAL_LINKS = [
    "@rules_cc//cc/toolchains/actions:cpp_link_executable",
    "@rules_cc//cc/toolchains/actions:cpp_link_dynamic_library",
]

_LinkerInfo = provider(
    "Capabilities declared by the selected linker distribution.",
    fields = ["supports_start_end_lib"],
)

def _catalogued_linker_impl(ctx):
    return [
        DefaultInfo(files = depset([ctx.file.src])),
        _LinkerInfo(supports_start_end_lib = "start_end_lib" in ctx.attr.linker_features),
    ]

catalogued_linker = rule(
    implementation = _catalogued_linker_impl,
    attrs = {
        "src": attr.label(allow_single_file = True, mandatory = True),
        "linker_features": attr.string_list(),
    },
)

def _optional_linker_files_impl(ctx):
    # Bazel decides whether to pass archives or object groups for the whole
    # configuration. Every selected linker must support the latter.
    supported = all([linker[_LinkerInfo].supports_start_end_lib for linker in ctx.attr.linkers])

    # A single-file plugin target can carry its shared libraries as runfiles.
    # Keep them in the same configuration as the plugin itself.
    runtimes = [plugin[DefaultInfo].default_runfiles.files for plugin in ctx.attr.plugins]
    return [
        DefaultInfo(files = depset(ctx.files.linkers + ctx.files.plugins, transitive = runtimes)),
        config_common.FeatureFlagInfo(value = "enabled" if supported else "disabled"),
    ]

_optional_linker_files = rule(
    implementation = _optional_linker_files_impl,
    attrs = {
        "linkers": attr.label_list(providers = [_LinkerInfo]),
        "plugins": attr.label_list(allow_files = True),
    },
)

def _requested(setting, labels):
    return select({
        str(Label("//toolchain/config:use_" + setting)): labels,
        "//conditions:default": [],
    })

def _test_link_mold(name, mold, without_thin_lto):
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
    return _requested("test_link_mold", [":" + name + "_test_link_mold"])

def _fat_lto(name, lld, mold, llvmgold, without_thin_lto):
    # Avoid running sanitizer instrumentation twice (llvm/llvm-project#159629).
    # Check action features so this also covers rule-local sanitizer requests.
    sanitizers = [":" + name + "_msan"]
    for feature in ["asan", "tsan"]:
        label = name + "_fat_lto_" + feature
        cc_external_feature(name = label, feature_name = feature, overridable = False)
        sanitizers.append(":" + label)
    cc_feature_constraint(
        name = name + "_allow_fat_lto",
        all_of = without_thin_lto,
        none_of = sanitizers,
    )
    allow_fat_lto = [":" + name + "_allow_fat_lto"]
    cc_args(
        name = name + "_fat_compile_args",
        actions = [
            "@rules_cc//cc/toolchains/actions:c_compile",
            "@rules_cc//cc/toolchains/actions:cpp_compile",
        ],
        args = _COMPILE_FLAGS,
        requires_any_of = allow_fat_lto,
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

    else:
        release_args = ["--ld-path=" + lld] + _COMPILE_FLAGS
        substitutions = {}
    cc_args(
        name = name + "_fat_link_args",
        actions = _FINAL_LINKS,
        args = release_args,
        format = substitutions,
        requires_any_of = allow_fat_lto,
        requires_false = "@rules_cc//cc/toolchains/variables:is_cc_test",
    )
    cc_feature(
        name = name + "_fat_link",
        feature_name = "fat_lto_link",
        args = [":" + name + "_fat_link_args"],
        requires_any_of = [":" + name + "_fat_objects"],
    )
    return _requested("fat_lto_objects", [":" + name + "_fat_objects", ":" + name + "_fat_link"])

def _preserve_text_sections(name, default_lld, release_lld, has_fat_lto):
    # Only non-test executables and final shared libraries use this layout.
    # A FatLTO release link may switch away from the configured default.
    if not default_lld and not (has_fat_lto and release_lld):
        return []
    requires = []
    if has_fat_lto and default_lld != release_lld:
        fat = ":" + name + "_fat_link"
        if release_lld:
            cc_feature_constraint(
                name = name + "_release_lld",
                all_of = [fat, ":" + name + "_allow_fat_lto"],
            )
            requires = [":" + name + "_release_lld"]
        else:
            cc_feature_constraint(
                name = name + "_default_lld",
                none_of = [fat],
            )
            requires = _requested("fat_lto_objects", [":" + name + "_default_lld"])
    cc_args(
        name = name + "_preserve_text_args",
        actions = _FINAL_LINKS,
        args = ["-Wl,-z,keep-text-section-prefix"],
        requires_any_of = requires,
        requires_false = "@rules_cc//cc/toolchains/variables:is_cc_test",
    )
    label = name + "_preserve_text_sections"
    cc_feature(
        name = label,
        feature_name = "preserve_text_sections",
        args = [":" + name + "_preserve_text_args"],
    )
    return [":" + label] if default_lld else _requested("fat_lto_objects", [":" + label])

def link_features(name, *, test_mold, release_mold, llvmgold, lld, llvm_major, default_lld):
    """Declare independent Linux link options and their sandbox inputs."""

    # Preserve Bazel's existing indexing, backend and final link protocol.
    cc_feature_constraint(
        name = name + "_without_thin_lto",
        none_of = ["@rules_cc//cc/toolchains/args/thin_lto:feature"],
    )
    without_thin_lto = [":" + name + "_without_thin_lto"]
    features = []
    linkers = []
    plugins = []
    if test_mold:
        features = features + _test_link_mold(name, test_mold, without_thin_lto)
        linkers = linkers + _requested("test_link_mold", [test_mold])

    if llvm_major >= 18:
        features = features + _fat_lto(name, lld, release_mold, llvmgold, without_thin_lto)
        if llvmgold:
            linkers = linkers + _requested("fat_lto_objects", [release_mold])
            plugins = _requested("fat_lto_objects", [llvmgold])

    features = features + _preserve_text_sections(name, default_lld, not llvmgold, llvm_major >= 18)
    _optional_linker_files(name = name + "_optional_linker_files", linkers = linkers, plugins = plugins)
    native.config_setting(
        name = name + "_supports_start_end_lib",
        flag_values = {":" + name + "_optional_linker_files": "enabled"},
    )
    return features
