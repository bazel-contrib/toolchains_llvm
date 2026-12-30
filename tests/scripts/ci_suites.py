"""Named CI scenarios, independent of runner allocation and dependency mode."""

from dataclasses import dataclass, field
import sys


@dataclass(frozen=True)
class Scenario:
    name: str
    command: tuple[str, ...]
    bazel: str = ""
    env: dict[str, str] = field(default_factory=dict)


def script(name, version, filename, *args, **env):
    return Scenario(name, ("bash", "tests/scripts/" + filename, *args), version, env)


def versions(name, filename, selections=("8.*", "9.*", "latest"), *args, **env):
    return [script(name + "-" + v.replace(".*", "").replace(".", "-"), v, filename, *args, **env)
            for v in selections]


BASE_GROUPS = ("quick", "core8", "core9", "features", "linkers", "distributions", "external", "cross", "llvm22")
# Allocation changes do not remove the native scenarios. Guest coverage is
# additional until a specific native scenario has demonstrated equivalence.
MACOS_MEMBERS = {
    "compatibility": ("quick", "core8", "core9"),
    "apple-tooling": ("linkers", "distributions", "llvm22"),
    "consumers": ("features", "external", "cross", "darwin-guest"),
}
MACOS_GROUPS = tuple(MACOS_MEMBERS)
LINUX_GROUPS = BASE_GROUPS + ("msan", "musl", "absolute", "system", "darwin-guest")
SANITIZER_GROUPS = ("core8", "core9", "cross", "msan")


def scenarios(host, group):
    """Every group is sequential; distinct Bazel aliases are deduplicated at run time."""
    if host not in ("linux", "macos"):
        raise ValueError("Unsupported host: " + host)
    if host == "macos" and group in MACOS_MEMBERS:
        return [case for member in MACOS_MEMBERS[group] for case in scenarios(host, member)]
    if group == "darwin-guest":
        return versions("darwin-sdk-execution", "run_darwin_linux_tests.sh", ("8.*", "9.*", "latest"))
    if group == "quick":
        return [
            Scenario("distribution-scripts", (sys.executable, "-m", "unittest", "discover", "-s", "utils", "-p", "*_test.py", "-v")),
            Scenario("tool-wrappers", (sys.executable, "-m", "unittest", "discover", "-s", "tests", "-p", "*_wrapper_test.py", "-v")),
            Scenario("ci-driver", (sys.executable, "-m", "unittest", "discover", "-s", "tests/scripts", "-p", "*_test.py", "-v")),
            *versions("internal", "run_toolchain_tests.sh"),
        ]
    if group in ("core8", "core9"):
        selections = ("8.*",) if group == "core8" else ("9.*", "latest")
        return [*versions("core", "run_tests.sh", selections, "-O", "-W"),
                *versions("wasm", "run_wasm_tests.sh", selections)]
    if group == "features":
        return [*versions("lazy-download", "run_lazy_download_test.sh"),
                *versions("feature-overrides", "run_feature_override_tests.sh")]
    if group == "linkers":
        result = versions("local-linker", "run_local_linker_tests.sh", ("9.*", "latest"))
        if host == "macos":
            result += versions("mold-manual", "run_mold_linker_tests.sh", ("8.*", "9.*"), "mold_manual")
            result += [script("packaged-sdk-compatibility", "9.*", "run_native_sdk_linker_test.sh")]
            result += versions("thin-lto", "run_darwin_thin_lto_tests.sh", ("8.*", "9.*", "latest"))
            result += [script("unsupported-msan", "9.0.0", "run_unsupported_msan_test.sh")]
        else:
            result += versions("fat-lto", "run_fat_lto_tests.sh", ("8.*", "9.*"))
            result += versions("mold-module", "run_mold_linker_tests.sh", ("8.*", "9.*", "latest"), "mold_module")
            result += versions("mold-manual", "run_mold_linker_tests.sh", ("8.*", "9.*", "latest"), "mold_manual")
        return result
    if group == "arm64" and host == "linux":
        return [script("reproducibility", "9.*", "run_reproducibility_tests.sh")]
    if group == "distributions":
        return [
            script("archive-xz", "9.2.0", "run_llvm_23_archive_test.sh", EXPECTED_LLVM_ARCHIVE_SUFFIX=".tar.xz"),
            script("archive-zstd", "9.3.0", "run_llvm_23_archive_test.sh", EXPECTED_LLVM_ARCHIVE_SUFFIX=".tar.zst"),
            *versions("hermetic-catalog", "run_hermetic_llvm_tests.sh"),
            script("reproducibility", "9.*", "run_reproducibility_tests.sh"),
        ]
    if group == "external":
        return versions("external-default", "run_external_tests.sh", TEST_STDLIB="default")
    if group.startswith("external-") and host == "linux":
        stdlib = group.removeprefix("external-")
        if stdlib not in ("libc++", "stdc++", "dynamic-stdc++"):
            raise ValueError("Unsupported standard library: " + stdlib)
        return versions("external-" + stdlib, "run_external_tests.sh", TEST_STDLIB=stdlib)
    if group == "cross":
        return [
            *versions("cross", "run_xcompile_tests.sh", ("9.*", "latest")),
            *versions("msan-catalog", "run_msan_catalogue_tests.sh", ("8.*", "9.*", "latest") if host == "linux" else ("9.*", "latest")),
        ]
    if group == "llvm22":
        result = [script("cpp-modules", "9.2.0", "run_cpp_modules_test.sh")]
        if host == "macos":
            result += versions("lsan", "run_lsan_macos_tests.sh", ("9.*", "latest"))
        else:
            result += [script("libcxx-abi2", "9.*", "run_libcxx_abi2_test.sh")]
        return result
    if group == "msan" and host == "linux":
        return versions("msan", "run_msan_tests.sh")
    if group == "musl" and host == "linux":
        return [case for v in ("8.*", "9.*", "latest") for case in (
            script("target-triple-" + v, v, "run_target_system_name_tests.sh"),
            script("musl-" + v, v, "run_musl_tests.sh"),
        )]
    if group == "absolute" and host == "linux":
        return versions("absolute-paths", "run_tests.sh", ("9.*", "latest"), "-t", "@llvm_toolchain_with_absolute_paths//:cc-toolchain-x86_64-linux", "-O")
    if group == "system" and host == "linux":
        return versions("system-paths", "run_tests.sh", ("9.*", "latest"), "-t", "@llvm_toolchain_with_system_llvm//:cc-toolchain-x86_64-linux", "-v", "16.0.0")
    raise ValueError("Unknown group: " + host + "/" + group)
