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

"""Check the actions that must stay native under a release marker."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc:defs.bzl", "cc_binary")

def _native_actions_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    links = [a for a in actions if a.mnemonic == "CppLink"]
    compiles = [a for a in actions if a.mnemonic == "CppCompile"]
    asserts.true(env, len(compiles) > 0)
    asserts.equals(env, 1 if ctx.attr.sanitizer else 2, len(links))
    for link in links:
        if ctx.attr.sanitizer:
            asserts.true(env, "-Wl,-z,keep-text-section-prefix" in link.argv, "LLD should retain the requested layout when sanitizers disable FatLTO")
        files = [f.basename for f in link.inputs.to_list()]
        asserts.equals(env, "LLVMgold.so" in files, any([f.startswith("libLTO.so.") for f in files]))
    for action in links + compiles:
        output = action.outputs.to_list()[0].short_path
        if ctx.attr.sanitizer:
            asserts.true(env, "-fsanitize=" + ctx.attr.sanitizer in action.argv, output)
        elif action.mnemonic == "CppCompile":
            asserts.true(env, "-ffat-lto-objects" in action.argv, output)
            continue
        for arg in action.argv:
            if arg in ["-flto=full", "-ffat-lto-objects", "-Wl,--fat-lto-objects"] or arg.startswith("--plugin="):
                asserts.fail(env, "Unexpected {} on {}".format(arg, output))
    return analysistest.end(env)

_native_actions_test = analysistest.make(
    _native_actions_impl,
    attrs = {"sanitizer": attr.string()},
)

def native_action_tests(name):
    """Exercise both dynamic test links and the toolchain's affected sanitizers."""
    _native_actions_test(name = name + "_dynamic", target_under_test = ":dynamic_test")
    tests = [":" + name + "_dynamic"]
    for feature, sanitizer in [("asan", "address"), ("msan", "memory"), ("tsan", "thread")]:
        target = name + "_" + feature
        cc_binary(
            name = target,
            srcs = ["main.cc"],
            deps = [":common"],
            features = [feature, "fat_lto_link", "preserve_text_sections"],
            tags = ["manual"],
        )
        _native_actions_test(
            name = target + "_test",
            target_under_test = ":" + target,
            sanitizer = sanitizer,
        )
        tests.append(":" + target + "_test")
    native.test_suite(name = name, tests = tests)
