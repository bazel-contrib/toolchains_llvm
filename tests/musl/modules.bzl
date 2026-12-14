"""Module-scanning regression for separate prebuilt target runtime headers."""

load("@bazel_features//:features.bzl", "bazel_features")
load("@rules_cc//cc:defs.bzl", "cc_binary", "cc_library")

def musl_module_test():
    """Create named-module targets only when Bazel supports their attributes."""
    if not bazel_features.cc.cc_toolchain_has_generate_modmap:
        return
    cc_library(name = "module_library", module_interfaces = ["module.cppm"])
    cc_binary(name = "module_smoke", srcs = ["module_main.cc"], deps = [":module_library"])
