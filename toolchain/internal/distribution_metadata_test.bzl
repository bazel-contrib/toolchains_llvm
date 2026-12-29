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

"""Catalogue profiles, host selection, and incompatible configuration tests."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load(":distribution_metadata.bzl", "catalogue_metadata", "catalogue_target_roots", "check_distribution_requirements", "distribution_requirements", "resolve_distribution_overlays", "resolve_target_runtime_archives")
load(":distributions_repo.bzl", "archive_version", "load_distribution_files")
load(":llvm_distributions.bzl", "testing")
load(":runtime_distributions.bzl", "runtime_entries", "runtime_package", "sanitizer_catalogs", "verify_manifest")
load(":runtime_selection.bzl", "compatible_runtimes", "resolve_source")

_ARCHIVE = "llvm-toolchain-minimal-23.1.2-linux-amd64-musl.tar.zst"
_META = {
    "strip_prefix": "",
    "platforms": {"linux-x86_64": "llvm-toolchain-minimal-{version}-linux-amd64-musl.tar.zst"},
    "requirements": {"features": ["-asan"], "stdlib": {"linux-x86_64": ["stdc++", "dynamic-stdc++"]}},
}

_OVERLAY = {"url": "https://example.test/{version}/libcxx-msan.tar.zst", "sha256": "0" * 64}
_OVERLAYS = {"libcxx-msan": {"23.1.2": {"linux-x86_64": _OVERLAY}}}

_PIN = dict(
    version = "22.1.8",
    revision = 3,
    compiler_rt_version = "23.1.2",
    compatible_compilers = ["23.1.2", "23.1.3"],
    triple = "x86_64-unknown-linux-gnu",
    libcxx_abi = 1,
    profile = "base",
    url = "https://example.test/runtime.tar.zst",
    sha256 = "1" * 64,
)

def _check_pin(entry, manifest = {}):
    package = runtime_package(entry, "linux-x86_64", "23.1.2", _PIN["triple"])
    schema = 2 if "glibc_version" in entry else 1
    verify_manifest(entry, dict(entry, schema_version = schema, inputs = {"url": "a" * 64}, method = "repack") | manifest)
    return package

def _invalid_pin_impl(ctx):
    changes = json.decode(ctx.attr.changes)
    if "catalog_schema" in changes:
        version = changes.pop("catalog_schema")
        data = {"schema_version": version, "target_runtimes": {"linux-x86_64": _PIN | changes}}
        runtime_entries(struct(attr = struct(runtime_catalog = "pin.json"), path = str, read = {"pin.json": json.encode(data)}.get))
    _check_pin(_PIN | changes, json.decode(ctx.attr.manifest))
    return []

_invalid_pin = rule(implementation = _invalid_pin_impl, attrs = {"changes": attr.string(), "manifest": attr.string()})

def _test_catalogs(name = "asan.json", feature = "asan", profile = "asan", target = "linux-x86_64", nested = False, glibc = "2.28"):
    base = Label("//:base.json")
    child = Label("//:asan.json")
    data = {
        str(base): json.encode(dict(
            schema_version = 2,
            target_runtimes = {"linux-x86_64": dict(_PIN, glibc_version = "2.28")},
            sanitizer_catalogs = {feature: name},
        )),
        str(child): json.encode(dict(
            schema_version = 2,
            target_runtimes = {target: dict(_PIN, profile = profile, glibc_version = glibc)},
            sanitizer_catalogs = {"tsan": "tsan.json"} if nested else {},
        )),
    }
    return sanitizer_catalogs(struct(path = str, read = data.get), base)

def _release_catalog(variant = "glibc-2.28", profile = "", baseline = "2.28", sanitizer = "asan"):
    target = "linux-x86_64"
    linux = dict(_PIN, glibc_version = "2.28")
    darwin = dict(_PIN, version = "23.1.2", triple = "aarch64-apple-darwin")
    darwin.pop("libcxx_abi")
    data = json.encode(dict(schema_version = 3, variants = {
        "darwin": {"base": {"darwin-aarch64": darwin}},
        "glibc-2.28": {
            "base": {target: linux},
            "asan": {target: dict(linux, profile = sanitizer, glibc_version = baseline, asan_ubsan = True)},
            "ubsan": {target: dict(linux, profile = "ubsan")},
        },
        "glibc-2.39": {"base": {target: dict(linux, glibc_version = "2.39")}},
        "musl-1.2.6": {"base": {target: dict(_PIN, triple = "x86_64-unknown-linux-musl", musl_version = "1.2.6")}},
    }))
    return struct(
        attr = struct(runtime_catalog = "release.json", runtime_variant = variant, catalogue_profile = profile),
        path = str,
        read = {"release.json": data}.get,
    )

def _invalid_catalogs_impl(ctx):
    changes = json.decode(ctx.attr.changes)
    if changes.pop("release", False):
        runtime_entries(_release_catalog(**changes))
    else:
        _test_catalogs(**changes)
    return []

_invalid_catalogs = rule(implementation = _invalid_catalogs_impl, attrs = {"changes": attr.string()})

def _unexpected_catalogue_read(label):
    fail("unexpected catalogue read for an excluded host: " + str(label))

def _resolve_test_source(os, source, platforms, glibc = "", musl = "", arch = "aarch64", version = ""):
    ctx = struct(os = None, path = str, read = _unexpected_catalogue_read if os == "darwin" and not version else (lambda _: "[]"))
    attrs = dict(
        exec_os = os,
        exec_arch = arch,
        supported_platforms = platforms,
        llvm_source = source,
        llvm_sources = {},
        llvm_versions = {} if version else {"linux-aarch64": "22.1.8"},
        llvm_version = version,
        glibc_version = glibc,
        musl_version = musl,
        distribution = "auto",
        use_builtin_llvm_distributions = True,
        extra_runtime_catalogs = [],
        extra_llvm_distribution_files = [],
        extra_llvm_distributions = {},
        urls = {},
        toolchain_roots = {},
        target_toolchain_roots = {},
        runtime_catalog = None,
        runtime_variant = "",
    )
    resolve_source(ctx, attrs, [])
    return attrs

def _invalid_source_impl(ctx):
    if ctx.attr.musl_os:
        _resolve_test_source(ctx.attr.musl_os, ctx.attr.source, [ctx.attr.musl_os], musl = "1.2.6", arch = "x86_64", version = "23.1.8")
    elif ctx.attr.baseline:
        _resolve_test_source("linux", ctx.attr.source, ["linux"], ctx.attr.baseline)
    else:
        _resolve_test_source("darwin", ctx.attr.source, ["darwin-aarch64"])
    return []

_invalid_source = rule(implementation = _invalid_source_impl, attrs = {"source": attr.string(), "baseline": attr.string(), "musl_os": attr.string()})

def _check_source_fallback(env):
    for source in ["hermetic", "prefer-hermetic"]:
        for platforms in [["linux"], ["darwin-x86_64"]]:
            attrs = _resolve_test_source("darwin", source, platforms)
            asserts.equals(env, {"linux-aarch64": "22.1.8"}, attrs["llvm_versions"])
            asserts.equals(env, None, attrs["runtime_catalog"])
    for glibc, musl in [("2.39", ""), ("", "1.2.6")]:
        darwin = _resolve_test_source("darwin", "prefer-hermetic", ["darwin"], glibc, musl, arch = "x86_64", version = "23.1.8")
        asserts.true(env, darwin["use_builtin_llvm_distributions"])
        asserts.equals(env, "23.1.8", darwin["llvm_version"])
        asserts.equals(env, None, darwin["runtime_catalog"])
    attrs = _resolve_test_source("linux", "prefer-hermetic", ["linux"])
    asserts.true(env, attrs["use_builtin_llvm_distributions"])
    asserts.equals(env, {"linux-aarch64": "22.1.8"}, attrs["llvm_versions"])
    asserts.equals(env, None, attrs["runtime_catalog"])

def _runtime_test_impl(ctx):
    env = unittest.begin(ctx)
    _check_source_fallback(env)
    darwin = dict(_PIN, version = "23.1.2", triple = "aarch64-apple-darwin")
    darwin.pop("libcxx_abi")
    data = {
        "darwin": {"darwin-aarch64": darwin},
        "glibc": {"linux-x86_64": dict(_PIN, glibc_version = "2.28")},
        "musl": {"linux-x86_64": dict(_PIN, triple = "x86_64-unknown-linux-musl", musl_version = "1.2.6")},
    }
    repo = struct(path = str, read = lambda name: json.encode(dict(schema_version = 1 if name == "darwin" else 2, target_runtimes = data[name])))
    for target, glibc, musl, selected in [
        ("linux-x86_64", "2.28", "", "glibc"),
        ("linux-x86_64", "", "1.2.6", "musl"),
        ("linux-x86_64", "2.39", "", None),
        ("linux-aarch64", "2.28", "", None),
        ("darwin-aarch64", "2.28", "", "darwin"),
        ("darwin-x86_64", "", "", None),
    ]:
        pins = compatible_runtimes(repo, data.keys(), target, glibc, musl)
        asserts.equals(env, {"23.1.2": selected, "23.1.3": selected} if selected else {}, pins)
        release = compatible_runtimes(_release_catalog(), ["release.json"], target, glibc, musl)
        if selected or (target == "linux-x86_64" and glibc == "2.39"):
            asserts.equals(env, {"23.1.2": "release.json", "23.1.3": "release.json"}, release)
        else:
            asserts.equals(env, {}, release)
    for variant, field, version in [("", "glibc_version", "2.28"), ("glibc-2.39", "glibc_version", "2.39"), ("musl-1.2.6", "musl_version", "1.2.6")]:
        asserts.equals(env, version, runtime_entries(_release_catalog(variant))["linux-x86_64"][field])
    profiles = sanitizer_catalogs(_release_catalog(), "release.json")
    asserts.equals(env, [["asan"], ["ubsan", "-asan"]], [p.features for p in profiles])
    for p in profiles:
        asserts.equals(env, "release.json", p.catalog)
        asserts.equals(env, p.features[0], runtime_entries(_release_catalog(profile = p.profile))["linux-x86_64"]["profile"])
    asserts.equals(env, [], sanitizer_catalogs(_release_catalog(), "release.json", "musl-1.2.6"))
    data["local"] = data["glibc"]
    pins = compatible_runtimes(repo, ["glibc"], "linux-x86_64", "2.28", "", ["local"])
    asserts.equals(env, {"23.1.2": "local", "23.1.3": "local"}, pins)
    _check_pin(dict(_PIN, fat_lto = True), {"method": "source"})
    catalogs = _test_catalogs()
    asserts.equals(env, 1, len(catalogs))
    asserts.equals(env, ["asan"], catalogs[0].features)
    standalone = _test_catalogs(feature = "ubsan", profile = "ubsan")
    asserts.equals(env, ["ubsan", "-asan"], standalone[0].features)
    asserts.equals(env, Label("//:asan.json"), catalogs[0].catalog)
    asserts.equals(env, ["linux-x86_64"], catalogs[0].targets)
    package = _check_pin(_PIN)
    asserts.equals(env, "23.1.2", package["compiler_rt_version"])
    asserts.true(env, "-msan" in package["runtime_requirements"]["features"])
    sanitized = _check_pin(dict(_PIN, profile = "msan"), {"method": "source"})
    asserts.true(env, "msan" in sanitized["runtime_requirements"]["features"])
    asserts.true(env, "-asan" in sanitized["runtime_requirements"]["features"])
    legacy = _check_pin(dict(_PIN, profile = "asan"))["runtime_requirements"]["features"]
    asserts.true(env, "asan" in legacy and "-ubsan" in legacy)
    asan = _check_pin(dict(_PIN, profile = "asan", asan_ubsan = True))["runtime_requirements"]["features"]
    asserts.true(env, "asan" in asan and "-tsan" in asan)
    asserts.false(env, "ubsan" in asan or "-ubsan" in asan)
    ubsan = _check_pin(dict(_PIN, profile = "ubsan"))["runtime_requirements"]["features"]
    asserts.true(env, "ubsan" in ubsan and "-asan" in ubsan)
    asserts.true(env, "-ubsan" in package["runtime_requirements"]["features"])
    for arch in ["x86_64", "aarch64"]:
        triple = arch + "-unknown-linux-musl"
        target = "linux-" + arch
        entry = dict(_PIN, triple = triple)
        musl = runtime_package(entry, target, "23.1.2", triple)
        asserts.equals(env, {target: ["musl"]}, musl["runtime_requirements"]["target_environments"])
        verify_manifest(entry, dict(entry, schema_version = 1, inputs = {"url": "a" * 64}, method = "source"))
    archive = "target-23.1.2-linux-aarch64.tar.zst"
    meta = catalogue_metadata({"target_runtimes": {"linux-aarch64": "target-{version}-linux-aarch64.tar.zst"}}, _ARCHIVE, "23.1.2")
    runtime = struct(version_string = "23.1.2", basename = archive, sha256 = "1" * 64, metadata = {"platforms": ["linux-aarch64"]})
    selected = resolve_target_runtime_archives(meta, {archive: runtime}, "23.1.2")
    asserts.equals(env, runtime, selected["linux-aarch64"])
    url = "https://example.test/release-23.1.2-2/" + archive
    for reference in [archive, url]:
        selected = resolve_target_runtime_archives({"target_runtimes": {"linux-aarch64": reference}}, {url: runtime}, "23.1.2")
        asserts.equals(env, runtime, selected["linux-aarch64"])

    # An exact identity wins even when a filename-only lookup is ambiguous.
    selected = resolve_target_runtime_archives({"target_runtimes": {"linux-aarch64": url}}, {url: runtime, url + "?other": runtime}, "23.1.2")
    asserts.equals(env, runtime, selected["linux-aarch64"])
    asserts.equals(env, {}, resolve_target_runtime_archives({}, {}, "23.1.2"))
    repositories = {"linux-aarch64": "@target_arm64//"}
    fallback = {"": "@compiler_x86//"}
    sysroots = {"linux-aarch64": "@arm_sysroot//:root"}
    asserts.equals(env, {"": "@compiler_x86//", "linux-aarch64": "@target_arm64//"}, catalogue_target_roots(meta, repositories, fallback, {}, "linux-x86_64", sysroots))
    standalone = {"linux-aarch64": {"url": url}}
    for configured in [{}, sysroots]:
        asserts.equals(env, fallback, catalogue_target_roots(meta, repositories, fallback, {}, "linux-aarch64", configured))
        asserts.equals(env, {"": "@compiler_x86//", "linux-aarch64": "@target_arm64//"}, catalogue_target_roots({}, repositories, fallback, {}, "linux-aarch64", configured, standalone))
    asserts.equals(env, fallback, catalogue_target_roots({}, repositories, fallback, {}, "linux-x86_64", {}, standalone))
    same = dict(distribution = url, target_runtimes = {"linux-aarch64": dict(distribution = url)})
    asserts.equals(env, fallback, catalogue_target_roots(same, repositories, fallback, {}, "linux-aarch64", sysroots))
    asserts.equals(env, fallback, catalogue_target_roots(meta, repositories, fallback, {}, "linux-x86_64", {}))
    explicit = {"linux-aarch64": "@user_runtime//"}
    for roots in [explicit, fallback]:
        asserts.equals(env, roots, catalogue_target_roots(meta, repositories, roots, roots, "linux-aarch64", {}, standalone))
    asserts.equals(env, explicit, catalogue_target_roots(meta, repositories, explicit, explicit, "linux-x86_64", sysroots))
    asserts.equals(env, fallback, catalogue_target_roots(meta, repositories, fallback, fallback, "linux-x86_64", sysroots))
    asserts.equals(env, {"": "@compiler_x86//"}, fallback)
    return unittest.end(env)

def _invalid_runtime_impl(ctx):
    archive = "target-23.1.2-linux-aarch64.tar.zst"
    runtime = struct(version_string = "22.1.8" if ctx.attr.case == "version" else "23.1.2", basename = archive, metadata = {"platforms": ["linux-x86_64" if ctx.attr.case == "platform" else "linux-aarch64"]})
    entries = {} if ctx.attr.case == "missing" else {archive: runtime}
    if ctx.attr.case == "ambiguous":
        entries = {"https://first.test/" + archive: runtime, "https://second.test/" + archive: runtime}
    resolve_target_runtime_archives({"target_runtimes": {"linux-aarch64": archive}}, entries, "23.1.2")
    return []

_invalid_runtime = rule(implementation = _invalid_runtime_impl, attrs = {"case": attr.string()})

def _overlay_test_impl(ctx):
    env = unittest.begin(ctx)
    metadata = catalogue_metadata(dict(_META, overlays = _OVERLAYS), _ARCHIVE, "23.1.2")
    selected = resolve_distribution_overlays(metadata, "linux-x86_64")
    asserts.equals(env, ["libcxx-msan"], selected.keys())
    asserts.equals(env, "https://example.test/23.1.2/libcxx-msan.tar.zst", selected["libcxx-msan"]["url"])
    asserts.equals(env, "0" * 64, selected["libcxx-msan"]["sha256"])
    asserts.equals(env, {}, resolve_distribution_overlays({}, "linux-x86_64", "https://legacy.test/libcxx.tar.gz"))
    cross_only = dict(metadata, target_runtimes = {"linux-x86_64": "runtime"})
    asserts.equals(env, {}, resolve_distribution_overlays(cross_only, "darwin-aarch64"))
    asserts.equals(env, selected, resolve_distribution_overlays(cross_only, "linux-x86_64"))
    return unittest.end(env)

def _metadata_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, {}, catalogue_metadata({}, "LLVM-23.1.2-Linux-X64.tar.xz", "23.1.2"))
    metadata = catalogue_metadata(_META, _ARCHIVE, "23.1.2")
    asserts.equals(env, ["linux-x86_64"], metadata["platforms"])
    asserts.equals(env, "", metadata["strip_prefix"])
    asserts.equals(env, _META["requirements"], metadata["requirements"])
    for archive, version in [(_ARCHIVE, "23.1.2"), ("clang+llvm-23.1.0-rc2-linux.tar.xz", "23.1.0-rc2"), ("LLVM-16.0.6-Linux.tar.xz", "16.0.6")]:
        asserts.equals(env, version, archive_version(archive))
    return unittest.end(env)

def _read_file(path):
    if path == "first":
        return json.encode(dict({
            _ARCHIVE: "old",
            _ARCHIVE.replace("23.1.2", "23.1.6"): "latest",
        }, _meta = dict(_META, base_url = {
            "": "https://example.test/llvm-{version}-2/",
            "23.1.6": "https://example.test/llvm-{version}-1/",
        })))
    return json.encode({_ARCHIVE: "new"})

def _merge_test_impl(ctx):
    env = unittest.begin(ctx)
    rctx = struct(path = lambda label: label, read = _read_file)
    entries, urls, metadata = load_distribution_files(rctx, ["first", "second"], with_metadata = True)
    asserts.equals(env, "new", entries[_ARCHIVE])
    asserts.equals(env, "https://example.test/llvm-23.1.2-2/" + _ARCHIVE, urls[_ARCHIVE])
    asserts.equals(env, _META["requirements"], metadata[_ARCHIVE]["requirements"])
    asserts.equals(env, "", metadata[_ARCHIVE]["strip_prefix"])
    latest = _ARCHIVE.replace("23.1.2", "23.1.6")
    asserts.equals(env, "latest", entries[latest])
    asserts.equals(env, "https://example.test/llvm-23.1.6-1/" + latest, urls[latest])
    asserts.equals(env, _META["requirements"], metadata[latest]["requirements"])
    return unittest.end(env)

def _selection_test_impl(ctx):
    env = unittest.begin(ctx)
    entries = testing.get_all_llvm_distributions(
        llvm_distributions = {},
        extra_llvm_distributions = {_ARCHIVE: "sha"},
        parsed_llvm_version = None,
        metadata = {_ARCHIVE: catalogue_metadata(_META, _ARCHIVE, "23.1.2")},
    )
    for bazel_version in ["7.7.2", "8.8.2", "9.2.0", "9.3.0"]:
        for os, arch, expected in [("linux", "x86_64", [_ARCHIVE]), ("linux", "aarch64", []), ("darwin", "x86_64", [])]:
            host = struct(os = os, arch = arch, dist = struct(name = os, version = ""))

            # Explicit mappings retain custom zstd selection on older Bazel:
            # these archives need not use official LLVM's large zstd window.
            asserts.equals(env, expected, testing.find_llvm_basename_list("23.1.2", entries, host, bazel_version = bazel_version))
            version, name, error = testing.required_llvm_release_name(version_or_requirements = "latest:major==23", all_llvm_distributions = entries, host_info = host, bazel_version = bazel_version)
            if expected:
                asserts.equals(env, "23.1.2", version)
                asserts.equals(env, _ARCHIVE, name)
                asserts.equals(env, None, error)
            else:
                asserts.true(env, error != None)

    # Mixing custom mappings and conventional LLVM archives must preserve
    # mapping precedence and apply the Bazel gate to conventional fallbacks.
    entries = testing.get_all_llvm_distributions(
        llvm_distributions = {
            "LLVM-23.1.2-Linux-{}.tar.{}".format(arch, compression): "1" * 64
            for arch in ["X64", "ARM64"]
            for compression in ["xz", "zst"]
        },
        extra_llvm_distributions = {_ARCHIVE: "sha"},
        parsed_llvm_version = None,
        metadata = {_ARCHIVE: catalogue_metadata(_META, _ARCHIVE, "23.1.2")},
    )
    for bazel_version, suffix in [("7.7.2", ".tar.xz"), ("8.8.2", ".tar.xz"), ("9.2.0", ".tar.xz"), ("9.3.0", ".tar.zst")]:
        for arch, expected in [("x86_64", _ARCHIVE), ("aarch64", "LLVM-23.1.2-Linux-ARM64" + suffix)]:
            host = struct(os = "linux", arch = arch, dist = struct(name = "ubuntu", version = "24.04"))
            basename, error = testing.find_llvm_basename_or_error("23.1.2", entries, host, bazel_version = bazel_version)
            asserts.equals(env, None, error)
            asserts.equals(env, expected, basename)
            version, basename, error = testing.required_llvm_release_name(version_or_requirements = "latest:major==23", all_llvm_distributions = entries, host_info = host, bazel_version = bazel_version)
            asserts.equals(env, None, error)
            asserts.equals(env, "23.1.2", version)
            asserts.equals(env, expected, basename)
    return unittest.end(env)

def _requirements_test_impl(ctx):
    env = unittest.begin(ctx)
    for stdlib in ["stdc++", "stdc++-14", "dynamic-stdc++", "dynamic-stdc++-14"]:
        check_distribution_requirements("minimal", _META["requirements"], "linux-x86_64", stdlib, [])
    check_distribution_requirements("minimal", _META["requirements"], "linux-x86_64", "stdc++", ["asan"], ["asan"])
    check_distribution_requirements("msan", {"features": ["msan"]}, "linux-x86_64", "builtin-libc++", ["msan", "unrelated"])
    for triple in ["x86_64-unknown-linux-gnu", "x86_64-musl-linux-gnu-elf"]:
        check_distribution_requirements("gnu-runtime", {"target_environments": {"linux-x86_64": ["gnu"]}}, "linux-x86_64", "builtin-libc++", [], target_system_name = triple)
    check_distribution_requirements("musl-runtime", {"target_environments": {"linux-x86_64": ["musl"]}}, "linux-x86_64", "builtin-libc++", [], target_system_name = "x86_64-unknown-linux-musl-elf")
    metadata = catalogue_metadata({"runtime_requirements": _META["requirements"]}, _ARCHIVE, "23.1.2")
    asserts.equals(env, _META["requirements"], metadata["runtime_requirements"])
    asserts.equals(env, {}, metadata.get("requirements", {}))
    return unittest.end(env)

def _failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.message)
    return analysistest.end(env)

_failure_test = analysistest.make(_failure_test_impl, expect_failure = True, attrs = {"message": attr.string()})

def _success_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, "compatible", target[config_common.FeatureFlagInfo].value)
    return analysistest.end(env)

_msan_enabled_test = analysistest.make(_success_test_impl, config_settings = {"//command_line_option:features": ["msan"]})
_asan_disabled_test = analysistest.make(_success_test_impl, config_settings = {"//command_line_option:features": ["asan", "-asan"]})
_msan_disabled_test = analysistest.make(_failure_test_impl, expect_failure = True, attrs = {"message": attr.string()}, config_settings = {"//command_line_option:features": ["msan", "-msan"]})

def _invalid_metadata_impl(ctx):
    catalogue_metadata(json.decode(ctx.attr.metadata), _ARCHIVE, "23.1.2")
    return []

_invalid_metadata = rule(implementation = _invalid_metadata_impl, attrs = {"metadata": attr.string()})

_metadata_test = unittest.make(_metadata_test_impl)
_merge_test = unittest.make(_merge_test_impl)
_selection_test = unittest.make(_selection_test_impl)
_requirements_test = unittest.make(_requirements_test_impl)
_overlay_test = unittest.make(_overlay_test_impl)
_runtime_test = unittest.make(_runtime_test_impl)

def _invalid_overlay_impl(ctx):
    metadata = catalogue_metadata({"overlays": _OVERLAYS}, _ARCHIVE, "23.1.2")
    resolve_distribution_overlays(metadata, ctx.attr.platform, ctx.attr.libcxx_url)
    return []

_invalid_overlay = rule(implementation = _invalid_overlay_impl, attrs = {"platform": attr.string(), "libcxx_url": attr.string()})

def distribution_metadata_test_suite(name):
    """Validate profiles without downloading LLVM, including analysis errors."""
    unittest.suite(name + "_unit", _metadata_test, _merge_test, _selection_test, _requirements_test, _overlay_test, _runtime_test)
    tests = [name + "_unit"]
    for case, features, test_rule in [("msan_enabled", ["msan"], _msan_enabled_test), ("asan_disabled", ["-asan"], _asan_disabled_test)]:
        subject = name + "_" + case + "_subject"
        test = name + "_" + case + "_test"
        distribution_requirements(name = subject, distribution = "test-profile", requirements = json.encode({"features": features}), target = "linux-x86_64", stdlib = "stdc++", tags = ["manual"])
        test_rule(name = test, target_under_test = subject)
        tests.append(test)
    for case, requirements, stdlib, message in [
        ("missing_msan", {"features": ["msan"]}, "builtin-libc++", "feature 'msan' must be enabled"),
        ("wrong_stdlib", _META["requirements"], "builtin-libc++", "stdlib 'builtin-libc++' is not supported"),
        ("unsupported_target", {"targets": ["linux-aarch64"]}, "builtin-libc++", "target linux-x86_64 is not supported"),
    ]:
        subject = name + "_" + case + "_subject"
        test = name + "_" + case + "_test"
        distribution_requirements(name = subject, distribution = "test-profile", requirements = json.encode(requirements), target = "linux-x86_64", stdlib = stdlib, tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = message)
        tests.append(test)
        if case == "missing_msan":
            disabled_test = name + "_msan_disabled_test"
            _msan_disabled_test(name = disabled_test, target_under_test = subject, message = message)
            tests.append(disabled_test)
    for case, runtime_requirements, triple, stdlib, message in [
        ("musl_with_gnu_runtime", {"target_environments": {"linux-x86_64": ["gnu"]}}, "x86_64-unknown-linux-musl-elf", "builtin-libc++", "unsupported ABI environment"),
        ("gnu_x32_with_gnu_runtime", {"target_environments": {"linux-x86_64": ["gnu"]}}, "x86_64-unknown-linux-gnux32", "builtin-libc++", "unsupported ABI environment"),
        ("runtime_stdlib", _META["requirements"], "x86_64-unknown-linux-gnu", "builtin-libc++", "stdlib 'builtin-libc++' is not supported"),
    ]:
        subject = name + "_" + case + "_subject"
        test = name + "_" + case + "_test"
        distribution_requirements(name = subject, distribution = "compiler", requirements = "{}", runtime_distribution = "selected-runtime", runtime_requirements = json.encode(runtime_requirements), target = "linux-x86_64", target_system_name = triple, stdlib = stdlib, tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = message)
        tests.append(test)
    for case, metadata, message in [
        ("conflicting_features", {"requirements": {"features": ["msan", "-msan"]}}, "both required and excluded"),
        ("unknown_requirement", {"requirements": {"typo": []}}, "only features, stdlib"),
        ("unknown_runtime_requirement", {"runtime_requirements": {"typo": []}}, "only features, stdlib"),
        ("bad_environments", {"runtime_requirements": {"target_environments": []}}, "map Linux target-platform keys"),
        ("bad_environment_target", {"runtime_requirements": {"target_environments": {"darwin-aarch64": ["gnu"]}}}, "unsupported catalogue ABI target-platform key"),
        ("empty_environments", {"runtime_requirements": {"target_environments": {"linux-x86_64": []}}}, "supported Linux ABI environments"),
        ("unknown_environment", {"runtime_requirements": {"target_environments": {"linux-x86_64": ["gnu2.17"]}}}, "supported Linux ABI environments"),
        ("bad_stdlib", {"requirements": {"stdlib": {"": "stdc++"}}}, "nonempty lists"),
        ("unmatched_platform", {"platforms": {"linux-x86_64": "typo-{version}.tar.zst"}}, "do not match archive"),
        ("platform_alias", {"platforms": {"linux-arm64": _ARCHIVE}}, "unsupported catalogue execution-platform key"),
        ("stdlib_target_typo", {"requirements": {"stdlib": {"linux-arm64": ["stdc++"]}}}, "unsupported catalogue stdlib target key"),
        ("overlay_version", {"overlays": {"libcxx-msan": {"22.1.8": {"linux-x86_64": _OVERLAY}}}}, "no archive matching LLVM 23.1.2"),
        ("overlay_path", {"overlays": {"../lib": {"23.1.2": {"linux-x86_64": _OVERLAY}}}}, "invalid catalogue overlay directory"),
        ("overlay_sha", {"overlays": {"libcxx-msan": {"23.1.2": {"linux-x86_64": dict(_OVERLAY, sha256 = "bad")}}}}, "hexadecimal SHA-256"),
        ("bad_runtime_map", {"target_runtimes": []}, "map target-platform keys"),
        ("bad_runtime_target", {"target_runtimes": {"linux-arm64": "foo"}}, "unsupported catalogue runtime target-platform key"),
        ("bad_runtime_archive", {"target_runtimes": {"linux-aarch64": []}}, "nonempty filename template"),
        ("bad_targets", {"requirements": {"targets": ["linux-arm64"]}}, "supported target-platform keys"),
    ]:
        subject = name + "_" + case + "_subject"
        test = name + "_" + case + "_test"
        _invalid_metadata(name = subject, metadata = json.encode(metadata), tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = message)
        tests.append(test)
    for case, platform, libcxx_url, message in [
        ("overlay_platform", "linux-aarch64", "", "no archive for execution platform linux-aarch64"),
        ("overlay_conflict", "linux-x86_64", "https://legacy.test/libcxx.tar.gz", "rather than mixing runtime sources"),
    ]:
        subject = name + "_" + case + "_subject"
        test = name + "_" + case + "_test"
        _invalid_overlay(name = subject, platform = platform, libcxx_url = libcxx_url, tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = message)
        tests.append(test)
    for case, message in [("missing", "not in the selected distribution data"), ("version", "must match compiler LLVM 23.1.2"), ("platform", "does not declare platform linux-aarch64"), ("ambiguous", "ambiguous catalogue target runtime")]:
        subject = name + "_runtime_" + case + "_subject"
        test = name + "_runtime_" + case + "_test"
        _invalid_runtime(name = subject, case = case, tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = message)
        tests.append(test)
    for source in ["hermetic", "prefer-hermetic"]:
        subject = name + "_" + source + "_included_subject"
        test = name + "_" + source + "_included_test"
        _invalid_source(name = subject, source = source, tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = "Missing LLVM version for darwin-aarch64")
        tests.append(test)
        subject = name + "_" + source + "_baseline_subject"
        test = name + "_" + source + "_baseline_test"
        _invalid_source(name = subject, source = source, baseline = "2.36", tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = "with required glibc 2.36")
        tests.append(test)
    for os, source in [("darwin", "hermetic"), ("linux", "prefer-hermetic")]:
        subject = name + "_" + os + "_musl_subject"
        test = name + "_" + os + "_musl_test"
        _invalid_source(name = subject, source = source, musl_os = os, tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = "No compatible hermetic compiler and runtime")
        tests.append(test)
    for case, changes, message in [
        ("label", {"name": "//other:asan.json"}, "same package"),
        ("feature", {"profile": "msan"}, "profile or target mismatch"),
        ("target", {"target": "linux-aarch64"}, "profile or target mismatch"),
        ("baseline", {"glibc": "2.39"}, "profile or target mismatch"),
        ("nested", {"nested": True}, "nested sanitizer_catalogs"),
        ("release_abi", {"release": True, "baseline": "2.39"}, "runtime ABI mismatch"),
        ("release_profile", {"release": True, "sanitizer": "tsan"}, "runtime profile or target mismatch"),
        ("release_missing", {"release": True, "variant": "glibc-2.36"}, "has no base profile"),
    ]:
        subject = name + "_catalog_" + case + "_subject"
        test = name + "_catalog_" + case + "_test"
        _invalid_catalogs(name = subject, changes = json.encode(changes), tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = message)
        tests.append(test)
    for case, changes, manifest, message in [
        ("version", {"version": "latest"}, {}, "exact X.Y.Z"),
        ("profile_format", {"compiler_rt_version": "22.1.8"}, {}, "compiler-rt major"),
        ("revision", {"revision": 0}, {}, "positive integer"),
        ("compiler", {"compatible_compilers": ["22.1.8"]}, {}, "not compatible"),
        ("triple", {"triple": "x86_64-unknown-linux-musl"}, {}, "triple or libc++ ABI"),
        ("abi", {"libcxx_abi": 2}, {}, "triple or libc++ ABI"),
        ("checksum", {"sha256": "g" * 64}, {}, "pinned SHA-256"),
        ("url", {"url": "http://example.test"}, {}, "HTTPS or local"),
        ("profile", {"profile": "unknown"}, {}, "unsupported runtime profile"),
        ("fat_profile", {"profile": "asan", "fat_lto": True}, {}, "Linux base runtime"),
        ("fat_manifest", {"fat_lto": True}, {"fat_lto": None}, "manifest mismatch for fat_lto"),
        ("fat_repack", {"fat_lto": True}, {}, "FatLTO requires a source build"),
        ("legacy_schema", {"glibc_version": "2.28", "catalog_schema": 1}, {}, "requires schema_version 2"),
        ("missing_libc", {"catalog_schema": 2}, {}, "requires schema_version 2"),
        ("legacy_manifest", {"glibc_version": "2.28"}, {"schema_version": 1}, "manifest schema_version mismatch"),
        ("glibc_version", {"glibc_version": "2.37"}, {}, "unsupported glibc version"),
        ("glibc_mismatch", {"glibc_version": "2.28"}, {"glibc_version": "2.39"}, "manifest mismatch for glibc_version"),
        ("unexpected_musl", {"musl_version": "1.2.6"}, {}, "unsupported musl version"),
        ("unmodified_msan", {"profile": "msan"}, {}, "instrumented source build"),
        ("provenance", {}, {"inputs": {}}, "missing provenance"),
        ("manifest_revision", {}, {"revision": 2}, "manifest mismatch for revision"),
        ("mixed_base", {"asan_ubsan": True}, {}, "asan_ubsan must be true on an ASan package or omitted"),
        ("mixed_type", {"profile": "asan", "asan_ubsan": "true"}, {}, "asan_ubsan must be true on an ASan package or omitted"),
        ("mixed_manifest", {"profile": "asan", "asan_ubsan": True}, {"asan_ubsan": None}, "manifest mismatch for asan_ubsan"),
        ("manifest_compiler", {}, {"compatible_compilers": ["22.1.8"]}, "manifest mismatch for compatible_compilers"),
    ]:
        subject = name + "_pin_" + case + "_subject"
        test = name + "_pin_" + case + "_test"
        _invalid_pin(name = subject, changes = json.encode(changes), manifest = json.encode(manifest), tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = message)
        tests.append(test)
    native.test_suite(name = name, tests = tests)
