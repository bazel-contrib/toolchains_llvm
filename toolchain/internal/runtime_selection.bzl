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

"""Choose the compiler family before applying first/latest to compatible pairs."""

load("//toolchain:glibc.bzl", "GLIBC_VERSIONS")
load("//toolchain:sysroot.bzl", "sysroot")
load(":common.bzl", "exec_os_arch_dict_value", "host_info", "platform_is_supported")
load(":distributions_repo.bzl", "load_jsonc")
load(":llvm_distributions.bzl", "select_hermetic_package")
load(":runtime_distributions.bzl", "release_profiles", "runtime_package")
load(":version_selectors.bzl", "version_selectors")

_HERMETIC = Label("//toolchain/distributions:hermetic_llvm.jsonc")
_INDEX = Label("//toolchain/distributions/runtimes:index.json")
_SOURCES = ["llvm", "prefer-hermetic", "hermetic"]
_MUSL = {
    "aarch64": "74712f97decb10adb6b68da22661fc2fab040d0f2456c92867d9777ba1d35d32",
    "x86_64": "8aa1f94d3aaf71375d3fc3e26e4b63664c298b67fc8eb20a0cdf80b4f0cad679",
}

def compatible_runtimes(ctx, catalogs, target, glibc, musl, extra = []):
    """Map each verified compiler version to a catalogue for the selected C ABI."""
    result = _compatible_pins(ctx, catalogs, target, glibc, musl)

    # A locally verified replacement can overlap a bundled release. Keep
    # ambiguity checks within each set, including between two local pins.
    result.update(_compatible_pins(ctx, extra, target, glibc, musl))
    return result

def _compatible_pins(ctx, catalogs, target, glibc, musl):
    result = {}
    for catalog in catalogs:
        data = load_jsonc(ctx, catalog)
        if data.get("schema_version") == 3:
            variant = "musl-" + musl if musl else "glibc-" + glibc
            if target.startswith("darwin-"):
                variant = "darwin"
            pin = release_profiles(data, variant).get("base", {}).get(target)
        else:
            pin = data["target_runtimes"].get(target)
        if not pin or pin["profile"] != "base":
            continue
        if target.startswith("linux-"):
            if musl and pin.get("musl_version") != musl:
                continue
            if not musl and pin.get("glibc_version") != glibc:
                continue
        runtime_package(pin, target)
        for version in pin["compatible_compilers"]:
            if version in result and result[version] != catalog:
                fail("Multiple compatible runtimes for LLVM {} on {}: {} and {}".format(version, target, result[version], catalog))
            result[version] = catalog
    return result

def _musl_sysroot(name, arch):
    # Use the same SDK pins and C++ exclusions as utils/build_runtime.py.
    package = "musl-sysroot-" + arch + "-linux-musl"
    repo = name + "_musl_" + arch
    sysroot(
        name = repo,
        exclude_patterns = ["package/usr/include/c++", "package/usr/lib/libc++*", "package/usr/lib/libunwind*", "package/usr/share/libc++"],
        sha256 = _MUSL[arch],
        strip_components = 1,
        url = "https://registry.npmjs.org/{}/-/{}-0.1.2.tgz".format(package, package),
    )
    return "@" + repo + "//sysroot:sysroot"

def resolve_source(ctx, attrs, overrides):
    """Resolve a native toolchain and its optional native musl variant."""
    source = attrs.pop("llvm_source")
    sources = attrs.pop("llvm_sources")
    glibc = attrs.pop("glibc_version")
    musl = attrs.pop("musl_version")
    extra = attrs.pop("extra_runtime_catalogs")
    if glibc and musl:
        fail("Specify glibc_version or musl_version, not both")
    if any([s not in _SOURCES for s in sources.values()]):
        fail("llvm_sources values must be one of " + str(_SOURCES))
    if not sources and source == "llvm" and not (glibc or musl or extra or overrides):
        return
    proxy = struct(attr = struct(llvm_sources = sources, **attrs), os = ctx.os, read = ctx.read)
    if not platform_is_supported(proxy):
        return
    host = host_info(proxy)
    target = host.os + "-" + host.arch
    source = exec_os_arch_dict_value(proxy, "llvm_sources")[1] or source
    if source == "llvm":
        if host.os == "linux" and (musl or overrides or glibc):
            fail("Automatic Linux runtimes require llvm_source = 'hermetic' or 'prefer-hermetic'")
        return
    if attrs["llvm_version"] and attrs["llvm_versions"]:
        fail("Specify llvm_version or llvm_versions, not both")
    if (attrs["distribution"] != "auto" or not attrs["use_builtin_llvm_distributions"] or
        any([attrs[k] for k in ["extra_llvm_distribution_files", "extra_llvm_distributions", "urls", "toolchain_roots", "target_toolchain_roots", "runtime_catalog", "runtime_variant"]])):
        fail("Automatic source selection cannot be combined with explicit compiler or runtime archives")
    selection = attrs["llvm_version"] or exec_os_arch_dict_value(proxy, "llvm_versions")[1]
    if not selection:
        fail("Missing LLVM version for " + target)
    selection = version_selectors.resolve_environment(ctx, selection)
    catalogs = [_INDEX.same_package_label(filename) for filename in load_jsonc(ctx, _INDEX)]
    compatible = compatible_runtimes(ctx, catalogs, target, glibc or "2.28", musl, extra)
    variants = []
    if host.os == "linux":
        if glibc and glibc not in GLIBC_VERSIONS:
            fail("Unsupported glibc version " + glibc)
        for override, version in overrides:
            if override["targets"] and target not in override["targets"]:
                continue
            pins = compatible_runtimes(ctx, catalogs, target, "", version, extra)
            compatible = {v: label for v, label in compatible.items() if v in pins}

            # The generated musl variant owns its native sysroot. Mask both
            # the inherited native path and any empty-key GNU fallback, while
            # preserving explicit roots for other targets.
            override["settings"]["sysroot"] = {target: ""}
            variants.append((override["settings"], pins, version))
    package = select_hermetic_package(ctx, _HERMETIC, host, selection, compatible, native.bazel_version) if compatible else None
    if not package:
        if glibc and host.os == "linux":
            available = []
            for baseline in GLIBC_VERSIONS:
                versions = compatible_runtimes(ctx, catalogs, target, baseline, "", extra)
                if versions:
                    available.append("{} (LLVM {})".format(baseline, ", ".join(sorted(versions))))
            fail(("No compatible hermetic compiler and runtime for LLVM {} on {} with required glibc {}. " +
                  "Catalogued glibc baselines: {}. An explicit glibc_version prevents fallback to the host sysroot.").format(
                selection,
                target,
                glibc,
                ", ".join(available) or "none",
            ))
        if source == "hermetic" or (host.os == "linux" and (musl or variants)):
            reason = "No compatible hermetic compiler and runtime for {} on {}".format(selection, target)
            if host.os == "linux":
                reason += " (glibc {}, musl {})".format(glibc, musl)
            fail(reason)
        return
    attrs.update(
        llvm_version = package.package_version,
        llvm_versions = {},
        extra_llvm_distribution_files = [_HERMETIC],
        use_builtin_llvm_distributions = False,
    )
    version = package.version_string
    if host.os == "darwin":
        attrs["darwin_runtime_catalog"] = compatible[version]
        return
    attrs["runtime_catalog"] = compatible[version]
    attrs["runtime_variant"] = "glibc-" + (glibc or "2.28")
    if musl:
        variants.append((attrs, compatible, musl))
    if variants:
        root = _musl_sysroot(attrs["name"], host.arch)
        for settings, pins, baseline in variants:
            settings["runtime_variant"] = "musl-" + baseline
            settings["runtime_catalog"] = pins[version]
            settings["catalogue_musl_sysroot"] = root
            settings["target_system_name"] = {target: host.arch + "-unknown-linux-musl"}
