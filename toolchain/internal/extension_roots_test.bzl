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

"""Root-tag migration tests, including absolute execution/target roots."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//toolchain/extensions:llvm.bzl", "testing")
load("//toolchain/internal:feature_overrides.bzl", "merge_override")
load("//toolchain/internal:sysroot.bzl", "native_runtime_sysroot", sysroot_testing = "testing")

def _root(path = "", label = None, targets = []):
    return struct(path = path, label = label, targets = targets)

def _roots_test_impl(ctx):
    env = unittest.begin(ctx)
    for kind in ["toolchain_root", "target_toolchain_root"]:
        asserts.equals(env, {"": "/opt/llvm"}, testing.root_dict([_root(path = "/opt/llvm")], kind, "llvm", True))
        asserts.equals(env, {"": "@llvm//vendor"}, testing.root_dict([_root(label = "@llvm//vendor:BUILD.bazel")], kind, "llvm", True))
        asserts.equals(
            env,
            {"": "/opt/default", "linux-aarch64": "/opt/arm64", "linux-x86_64": "/opt/x64"},
            testing.root_dict([
                _root(path = "/opt/default"),
                _root(path = "/opt/arm64", targets = ["linux-aarch64"]),
                _root(path = "/opt/x64", targets = ["linux-x86_64"]),
            ], kind, "llvm", True),
        )

    # An omitted target list becomes the empty key and must apply as a
    # fallback. Explicit target entries always take precedence.
    roots = testing.root_dict([
        _root(path = "/opt/default"),
        _root(path = "/opt/arm64", targets = ["linux-aarch64"]),
    ], "sysroot", "llvm", False)
    asserts.equals(env, ("/opt/default", None), sysroot_testing.sysroot_path(roots, "linux", "x86_64"))
    asserts.equals(env, ("/opt/arm64", None), sysroot_testing.sysroot_path(roots, "linux", "aarch64"))
    asserts.equals(env, (None, None), sysroot_testing.sysroot_path({}, "linux", "x86_64"))

    # A musl base can have a GNU feature override. Only use the generated
    # musl sysroot when the selected runtime is actually musl.
    base = dict(
        catalogue_glibc_roots = {"@glibc//:root": "x86_64-2.39"},
        catalogue_musl_sysroot = "@musl//:root",
        sysroot = {},
    )
    gnu = {"glibc_version": "2.39"}
    musl = {"musl_version": "1.2.6"}
    for sysroot, pin, expected in [
        ({"linux-x86_64": "/opt/gnu"}, gnu, "/opt/gnu"),
        ({"": "/opt/default"}, gnu, "/opt/default"),
        ({"linux-aarch64": "/opt/cross"}, musl, "@musl//:root"),
        ({"linux-x86_64": "/opt/musl"}, musl, "/opt/musl"),
        ({}, gnu, "@glibc//:root"),
        ({}, musl, "@musl//:root"),
        ({}, {}, None),
    ]:
        merged = merge_override(base, {"sysroot": sysroot})
        asserts.equals(env, expected, native_runtime_sysroot(struct(**merged), "x86_64", pin))
    return unittest.end(env)

def _invalid_root_impl(ctx):
    roots = {
        "missing": [_root()],
        "both": [_root(path = "/opt/llvm", label = "@llvm//:BUILD")],
        "relative": [_root(path = "relative/llvm")],
        "duplicate": [_root(path = "/opt/one"), _root(path = "/opt/two")],
    }
    testing.root_dict(roots[ctx.attr.kind], "target_toolchain_root", "llvm", True)
    return []

_invalid_root = rule(implementation = _invalid_root_impl, attrs = {"kind": attr.string()})

def _failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.message)
    return analysistest.end(env)

_failure_test = analysistest.make(_failure_test_impl, expect_failure = True, attrs = {"message": attr.string()})
_roots_test = unittest.make(_roots_test_impl)

def extension_roots_test_suite(name):
    """Check label/path roots, target scoping and invalid declarations."""
    tests = []
    for kind, message in {
        "missing": "must have either path or label, but not both",
        "both": "must have either path or label, but not both",
        "relative": "must have an absolute path value",
        "duplicate": "duplicate target",
    }.items():
        subject = name + "_" + kind + "_subject"
        test = name + "_" + kind + "_test"
        _invalid_root(name = subject, kind = kind, tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = message)
        tests.append(test)
    test = name + "_valid_test"
    _roots_test(name = test)
    tests.append(test)
    native.test_suite(name = name, tests = tests)
