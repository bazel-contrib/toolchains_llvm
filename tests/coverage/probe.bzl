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

"""Check the compile flags seen by custom rules under instrumentation_filter."""

load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")

def _probe_impl(ctx):
    toolchain = find_cc_toolchain(ctx)
    features = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = toolchain,
        requested_features = ctx.features,
        # This probe has no module map or module_name for layering_check.
        unsupported_features = ctx.disabled_features + ["layering_check"],
    )
    variables = cc_common.create_compile_variables(
        feature_configuration = features,
        cc_toolchain = toolchain,
    )
    if ctx.coverage_instrumented() != ctx.attr.selected:
        fail("Unexpected instrumentation filter for {}".format(ctx.label))

    # Older feature configurations request only 'coverage' for both targets.
    split = cc_common.is_enabled(feature_configuration = features, feature_name = "coverage_enabled")
    expect_flags = ctx.attr.selected or not split
    for action in [ACTION_NAMES.c_compile, ACTION_NAMES.cpp_compile]:
        args = cc_common.get_memory_inefficient_command_line(
            feature_configuration = features,
            action_name = action,
            variables = variables,
        )
        for flag in ["-fprofile-instr-generate", "-fcoverage-mapping"]:
            if (flag in args) != expect_flags:
                fail("{} {} expected {} present = {}, got {}".format(ctx.label, action, flag, expect_flags, args))
    return []

coverage_probe = rule(
    implementation = _probe_impl,
    attrs = {"selected": attr.bool(mandatory = True)},
    fragments = ["cpp"],
    toolchains = ["@bazel_tools//tools/cpp:toolchain_type"],
)
