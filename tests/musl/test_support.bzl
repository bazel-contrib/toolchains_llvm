"""Test-runner support for this fixture's QEMU-aware shell test."""

load("@bazel_features//:features.bzl", "bazel_features")

def musl_test_toolchain(name):
    """Let the ARM64 shell test run on Linux x86_64 through its QEMU runner.

    Args:
        name: Name of the fixture's emulated-test toolchain.
    """
    if bazel_features.toolchains.has_default_test_toolchain_type:
        native.toolchain(
            name = name,
            toolchain = "@bazel_tools//tools/test:empty_toolchain",
            toolchain_type = "@bazel_tools//tools/test:default_test_toolchain_type",
            exec_compatible_with = ["@platforms//os:linux", "@platforms//cpu:x86_64"],
            target_compatible_with = ["@platforms//os:linux", "@platforms//cpu:aarch64"],
            use_target_platform_constraints = False,
        )
