# Copyright 2020 The Bazel Authors.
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

load("@bazel_tools//tools/build_defs/repo:http.bzl", "http_archive")
load("//toolchain:darwin_config.bzl", "darwin_config_repository")
load("//toolchain:setup_distributions.bzl", "setup_llvm_distributions")

def bazel_toolchain_dependencies():
    # Materialize the merged LLVM distribution table. In bzlmod this is done
    # by the `llvm_distributions` module extension; in WORKSPACE mode the
    # consumer calls `bazel_toolchain_dependencies()` which dispatches here.
    setup_llvm_distributions()

    if not native.existing_rule("llvm_darwin_config"):
        darwin_config_repository(name = "llvm_darwin_config")

    # Load rules_cc if the user has not defined them.
    if not native.existing_rule("rules_cc"):
        http_archive(
            name = "rules_cc",
            urls = ["https://github.com/bazelbuild/rules_cc/releases/download/0.2.31/rules_cc-0.2.31.tar.gz"],
            sha256 = "e1922c18da2a3b8514a45d9c086ed840468c93b8ff1449f25bb837006733729e",
            strip_prefix = "rules_cc-0.2.31",
        )

    # The pinned Darwin configuration uses apple_support's Xcode provider.
    if not native.existing_rule("apple_support"):
        http_archive(
            name = "apple_support",
            sha256 = "ffa6c61a7d07345525ba299fe328a2ea9cafd146eff4996ad68e63abecd58aaa",
            urls = ["https://github.com/bazelbuild/apple_support/releases/download/2.14.0/apple_support.2.14.0.tar.gz"],
        )

    # Load bazel_skylib if the user has not defined them.
    if not native.existing_rule("bazel_skylib"):
        http_archive(
            name = "bazel_skylib",
            urls = [
                "https://mirror.bazel.build/github.com/bazelbuild/bazel-skylib/releases/download/1.9.2/bazel-skylib-1.9.2.tar.gz",
                "https://github.com/bazelbuild/bazel-skylib/releases/download/1.9.2/bazel-skylib-1.9.2.tar.gz",
            ],
            sha256 = "37cdfbc6faefea94f7b37760a305c98c08981116c2bc9e821e3b423221fad8c8",
        )

    # Load bazel_features if the user has not defined them.
    if not native.existing_rule("bazel_features"):
        http_archive(
            name = "bazel_features",
            sha256 = "6791dbf85c0a8edf5be06d74bdf5161470dc91a802f4734cbf84d7d335cb3d9e",
            strip_prefix = "bazel_features-1.57.0",
            url = "https://github.com/bazel-contrib/bazel_features/releases/download/v1.57.0/bazel_features-v1.57.0.tar.gz",
        )

    if not native.existing_rule("mboworks_bzl"):
        http_archive(
            name = "mboworks_bzl",
            url = "https://github.com/mboworks/bzl/releases/download/0.8.0/bzl-0.8.0.tar.gz",
            sha256 = "1a1494423bd40de09f01d9a06fd6f811d49a3a095970bfae82c9280191ab5f90",
            strip_prefix = "bzl-0.8.0",
        )
