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

"""Target ABI parsing, validation, and cross-runtime selection regressions."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":target_triples.bzl", "select_target_stdlib", "target_environment_from_triple", "target_libc_from_triple", "target_sysroot_tuple", "target_triple_error")

def _valid_test_impl(ctx):
    env = unittest.begin(ctx)
    for pair, triple in [
        ("linux-x86_64", "x86_64-unknown-linux-gnu"),
        ("linux-x86_64", "x86_64-musl-linux-gnu"),
        ("linux-x86_64", "x86_64-unknown-linux-musl"),
        ("linux-x86_64", "x86_64-unknown-linux-musl-elf"),
        ("linux-aarch64", "aarch64-alpine-linux-musl"),
        ("linux-armv7", "armv7-unknown-linux-musleabi"),
        ("linux-armv7", "armv7-unknown-linux-musleabihf-elf"),
        ("linux-armv7", "armv7a-unknown-linux-gnueabihf"),
        ("linux-riscv64", "riscv64-unknown-linux-gnu"),
        ("darwin-aarch64", "arm64-apple-macosx27.0"),
        ("darwin-x86_64", "x86_64-apple-darwin26"),
        ("none-riscv32", "riscv32-unknown-none-elf"),
        ("none-x86_64", "x86_64-unknown-none"),
        ("wasm32", "wasm32-unknown-unknown"),
        ("wasip1-wasm32", "wasm32-wasip1"),
        ("wasip1-wasm64", "wasm64-unknown-wasip1"),
    ]:
        asserts.equals(env, "", target_triple_error(pair, triple), triple)
    return unittest.end(env)

def _invalid_test_impl(ctx):
    env = unittest.begin(ctx)
    for pair, triple, message in [
        ("", "x86_64-unknown-linux-musl", "empty key"),
        ("linux-x86_64", "", "nonempty"),
        ("linux-x86_64", "x86_64-linux-musl", "arch-vendor-linux"),
        ("linux-x86_64", "x86_64--linux-musl", "malformed"),
        ("linux-x86_64", "x86_64-unknown-linux-musl/../../escape", "invalid character"),
        ("linux-x86_64", 'x86_64-unknown-linux-musl"', "invalid character"),
        ("linux-x86_64", "x86_64-unknown-linux-musl\n", "invalid character"),
        ("linux-x86_64", "aarch64-unknown-linux-musl", "does not match x86_64"),
        ("linux-x86_64", "x86_64-unknown-darwin-musl", "arch-vendor-linux"),
        ("linux-x86_64", "x86_64-unknown-linux-muslgarbage", "unsupported Linux environment"),
        ("linux-x86_64", "x86_64-unknown-linux-gnu2.17", "unsupported Linux environment"),
        ("linux-x86_64", "x86_64-unknown-linux-unknown", "unsupported Linux environment"),
        ("linux-x86_64", "x86_64-unknown-linux-musl-coff", "unsupported Linux object format"),
        ("darwin-aarch64", "aarch64-unknown-linux-musl", "Darwin or macosx"),
        ("wasip1-wasm32", "wasm32-unknown-linux", "WASI Preview 1"),
    ]:
        asserts.true(env, message in target_triple_error(pair, triple), triple)
    return unittest.end(env)

def _libc_test_impl(ctx):
    env = unittest.begin(ctx)
    for triple, expected in {
        "x86_64-musl-linux-gnu-elf": "gnu",
        "x86_64-unknown-linux-musl-elf": "musl",
        "x86_64-unknown-linux-gnux32": "gnux32",
        "armv7-alpine-linux-musleabihf-elf": "musleabihf",
        "aarch64-apple-macosx": "",
    }.items():
        asserts.equals(env, expected, target_environment_from_triple(triple), triple)
    asserts.equals(env, "x86_64-linux-gnu", target_sysroot_tuple("x86_64-musl-linux-gnu"))
    asserts.equals(env, "x86_64-linux-musl", target_sysroot_tuple("x86_64-unknown-linux-musl-elf"))
    asserts.equals(env, "armv7-linux-musleabihf", target_sysroot_tuple("armv7-alpine-linux-musleabihf-elf"))
    for triple, expected in {
        "x86_64-unknown-linux-gnu": "glibc",
        "x86_64-musl-linux-gnu": "glibc",
        "armv7-unknown-linux-gnueabihf": "glibc",
        "x86_64-unknown-linux-musl": "musl",
        "x86_64-unknown-linux-musl-elf": "musl",
        "armv7-alpine-linux-musleabihf-elf": "musl",
        "aarch64-unknown-linux-musl": "musl",
        "x86_64-unknown-linux-muslgarbage": "",
        "aarch64-apple-macosx": "",
        "riscv32-unknown-none-elf": "",
    }.items():
        asserts.equals(env, expected, target_libc_from_triple(triple), triple)
    return unittest.end(env)

def _stdlib_test_impl(ctx):
    env = unittest.begin(ctx)
    for exec_os, exec_arch, target_os, target_arch in [
        ("linux", "x86_64", "linux", "aarch64"),
        ("darwin", "aarch64", "linux", "x86_64"),
        ("linux", "x86_64", "linux", "armv7"),
    ]:
        asserts.equals(env, "stdc++", select_target_stdlib("builtin-libc++", exec_os, exec_arch, target_os, target_arch))
        asserts.equals(env, "builtin-libc++", select_target_stdlib("builtin-libc++", exec_os, exec_arch, target_os, target_arch, "exec/", "target/"))
        asserts.equals(env, "stdc++", select_target_stdlib("builtin-libc++", exec_os, exec_arch, target_os, target_arch, "shared/", "shared/"))
        for stdlib in ["libc++", "stdc++", "stdc++-14", "dynamic-stdc++", "libc", "none"]:
            asserts.equals(env, stdlib, select_target_stdlib(stdlib, exec_os, exec_arch, target_os, target_arch, "exec/", "target/"))
    asserts.equals(env, "builtin-libc++", select_target_stdlib("builtin-libc++", "linux", "x86_64", "linux", "x86_64"))
    asserts.equals(env, "builtin-libc++", select_target_stdlib("builtin-libc++", "darwin", "aarch64", "darwin", "x86_64"))
    for exec_arch in ["x86_64", "aarch64"]:
        for exec_root, target_root in [("exec/", "exec/"), ("exec/", "sdk/")]:
            asserts.equals(env, "builtin-libc++", select_target_stdlib("builtin-libc++", "linux", exec_arch, "darwin", "aarch64", exec_root, target_root), "Darwin targets use SDK libc++, never a Linux libstdc++ fallback")
    return unittest.end(env)

_valid_test = unittest.make(_valid_test_impl)
_invalid_test = unittest.make(_invalid_test_impl)
_libc_test = unittest.make(_libc_test_impl)
_stdlib_test = unittest.make(_stdlib_test_impl)

def target_triples_test_suite(name):
    """Test target-triple validation and runtime selection without LLVM downloads."""
    unittest.suite(name, _valid_test, _invalid_test, _libc_test, _stdlib_test)
