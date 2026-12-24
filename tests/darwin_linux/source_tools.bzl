"""Source-built CLI tools owned by this example, not by rules_kido."""

load("@rules_go//go:def.bzl", "go_cross_binary")
load("@rules_kido//kido/private:toolchains.bzl", "declare_toolchains")

# buildifier: disable=unnamed-macro
def declare_source_tools():
    """Declare pinned Linux CLI cross-builds and select them for this example."""
    for arch, cpu in [("amd64", "x86_64"), ("arm64", "aarch64")]:
        native.platform(
            name = "linux_" + arch + "_source_platform",
            constraint_values = ["@platforms//os:linux", "@platforms//cpu:" + cpu],
        )
        go_cross_binary(
            name = "linux_" + arch + "_source_cli",
            compilation_mode = "opt",
            platform = ":linux_" + arch + "_source_platform",
            sdk_version = "1.26.3",
            target = "@com_github_kido_sh_kido//cmd/kido",
            tags = ["manual"],
        )
    declare_toolchains(kido_clis = {
        "amd64": Label(":linux_amd64_source_cli"),
        "arm64": Label(":linux_arm64_source_cli"),
    })
