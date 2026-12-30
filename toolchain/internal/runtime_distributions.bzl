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

"""Target runtime repositories paired with an execution-platform compiler."""

load("@bazel_tools//tools/build_defs/repo:utils.bzl", "get_auth")
load("//toolchain:glibc.bzl", "GLIBC_VERSIONS")
load(":distributions_repo.bzl", "load_jsonc")

_PROFILES = {
    "base": [],
    "asan": ["asan", "asan_cxx", "asan_static", "asan-preinit"],
    "msan": ["msan", "msan_cxx"],
    "rtsan": ["rtsan"],
    "tsan": ["tsan", "tsan_cxx"],
    "lsan": ["lsan"],
    "ubsan": ["ubsan_standalone", "ubsan_standalone_cxx", "ubsan_loop_detect"],
}

def _release(value):
    return type(value) == "string" and len(value.split(".")) == 3 and all([part.isdigit() for part in value.split(".")])

def _sha256(value):
    return type(value) == "string" and len(value) == 64 and all([c in "0123456789abcdef" for c in value.elems()])

def _schema(entry):
    # Prevent older readers from silently using the host glibc instead of
    # applying the deployment sysroot recorded by a versioned pin.
    return 2 if "glibc_version" in entry or "musl_version" in entry else 1

def _entries(data):
    entries = data.get("target_runtimes")
    if type(entries) != "dict" or not entries:
        fail("runtime_catalog requires a nonempty target_runtimes map")
    for target, entry in entries.items():
        if type(entry) != "dict" or data.get("schema_version") != _schema(entry):
            fail("runtime_catalog requires schema_version 2 for versioned libc pins and 1 for unversioned pins")
        if target not in ["linux-x86_64", "linux-aarch64"]:
            fail("unsupported standalone runtime target " + target)
    return entries

def release_profiles(data, variant):
    """Read the profile maps of one ABI from a release without fetching any archives."""
    variants = data.get("variants")
    if type(variants) != "dict" or not variants or "target_runtimes" in data or "sanitizer_catalogs" in data:
        fail("schema_version 3 requires a nonempty variants map")
    if variant not in variants:
        return {}
    profiles = variants[variant]
    if type(profiles) != "dict" or "base" not in profiles:
        fail("missing base runtime for " + variant)
    for profile, entries in profiles.items():
        if profile not in _PROFILES or type(entries) != "dict" or not entries:
            fail("invalid runtime profile {} for {}".format(profile, variant))
        for target, pin in entries.items():
            if type(pin) != "dict" or pin.get("profile") != profile or target not in profiles["base"]:
                fail("runtime profile or target mismatch for {} on {}".format(profile, target))
            if variant == "darwin":
                if target != "darwin-aarch64" or profile != "base":
                    fail("expected Darwin AArch64 base runtime")
            else:
                family, _, version = variant.partition("-")
                if (family not in ["glibc", "musl"] or not version or pin.get(family + "_version") != version or
                    target not in ["linux-x86_64", "linux-aarch64"]):
                    fail("runtime ABI mismatch for {} on {}".format(variant, target))
            runtime_package(pin, target)
    return profiles

def runtime_entries(rctx):
    """Read just the pins. Registration of inactive variants must not fetch archives."""
    if not rctx.attr.runtime_catalog:
        return {}
    data = load_jsonc(rctx, rctx.attr.runtime_catalog)
    if data.get("schema_version") != 3:
        return _entries(data)
    variant = rctx.attr.runtime_variant or "glibc-2.28"
    profile = rctx.attr.catalogue_profile or "base"
    entries = release_profiles(data, variant).get(profile)
    if not entries:
        fail("runtime catalogue has no {} profile for {}".format(profile, variant))
    return entries

def _sanitizer(feature, label, entries, profile = ""):
    # The ASan package supplies both runtimes in a combined build.
    features = ["ubsan", "-asan"] if feature == "ubsan" else [feature]
    return struct(features = features, catalog = label, profile = profile, targets = sorted(entries.keys()))

def sanitizer_catalogs(ctx, catalog, variant = ""):
    """Resolve inline release profiles or legacy package-relative sanitizer catalogues."""
    if not catalog:
        return []
    data = load_jsonc(ctx, catalog)
    if data.get("schema_version") == 3:
        profiles = release_profiles(data, variant or "glibc-2.28")
        return [_sanitizer(key, catalog, entries, key) for key, entries in profiles.items() if key != "base"]
    profiles = data.get("sanitizer_catalogs", {})
    if type(profiles) != "dict":
        fail("sanitizer_catalogs must map sanitizer features to catalogue filenames")
    if not profiles:
        return []
    base = _entries(data)
    if any([type(entry) != "dict" or entry.get("profile") != "base" for entry in base.values()]):
        fail("only a base runtime catalogue may declare sanitizer_catalogs")
    result = []
    for feature, filename in profiles.items():
        if feature == "base" or feature not in _PROFILES:
            fail("unknown runtime sanitizer " + feature)
        if type(filename) != "string" or "/" in filename or ":" in filename or not filename.endswith((".json", ".jsonc")):
            fail("expected a sanitizer catalogue filename in the same package")
        label = catalog.same_package_label(filename)
        child = load_jsonc(ctx, label)
        if child.get("sanitizer_catalogs"):
            fail("nested sanitizer_catalogs are not supported")
        entries = _entries(child)
        for target, pin in entries.items():
            if (type(pin) != "dict" or pin.get("profile") != feature or
                target not in base or pin.get("triple") != base[target].get("triple") or
                pin.get("glibc_version") != base[target].get("glibc_version")):
                fail("runtime sanitizer profile or target mismatch for {} on {}".format(feature, target))

        result.append(_sanitizer(feature, label, entries))
    return result

def runtime_package(entry, target, compiler_version = None, triple = None):
    """Validate an independently versioned package before downloading it."""
    if type(entry) != "dict" or not _release(entry.get("version")):
        fail("runtime version must be an exact X.Y.Z release")
    if type(entry.get("revision")) != "int" or entry["revision"] < 1:
        fail("runtime revision must be a positive integer")
    darwin = target == "darwin-aarch64"
    prefix = target.removeprefix("linux-") + "-unknown-linux-"
    expected = entry.get("triple")
    if darwin:
        if expected != "aarch64-apple-darwin" or "libcxx_abi" in entry or triple not in [None, expected]:
            fail("Darwin runtime requires aarch64-apple-darwin and SDK libc++")
    elif expected not in [prefix + "gnu", prefix + "musl"] or triple not in [None, expected] or entry.get("libcxx_abi") != 1:
        fail("runtime triple or libc++ ABI mismatch for {} (configured {}, package {}, ABI 1 required)".format(target, triple, expected))
    environment = expected.removeprefix(prefix)
    if "glibc_version" in entry and (environment != "gnu" or entry["glibc_version"] not in GLIBC_VERSIONS):
        fail("unsupported glibc version or target in runtime catalogue")
    if "musl_version" in entry and (environment != "musl" or entry["musl_version"] != "1.2.6"):
        fail("unsupported musl version or target in runtime catalogue")
    rt = entry.get("compiler_rt_version", entry["version"])
    if not _release(rt):
        fail("compiler-rt version must be an exact X.Y.Z release")
    allowed = entry.get("compatible_compilers")
    if type(allowed) != "list" or not allowed or not all([_release(v) for v in allowed]) or (compiler_version != None and compiler_version not in allowed):
        fail("runtime {}-r{} is not compatible with compiler LLVM {}".format(entry["version"], entry["revision"], compiler_version))
    if any([v.split(".")[0] != rt.split(".")[0] for v in allowed]):
        fail("compiler-rt major must match all compatible compiler versions")
    if not _sha256(entry.get("sha256")):
        fail("runtime requires a pinned SHA-256")
    url = entry.get("url", "")
    if type(url) != "string" or not (url.startswith("https://") or url.startswith("file:///")):
        fail("runtime requires an HTTPS or local file URL")
    profile = entry.get("profile")
    if profile not in _PROFILES:
        fail("unsupported runtime profile: {}".format(profile))
    if "fat_lto" in entry and (darwin or profile != "base" or entry["fat_lto"] != True):
        fail("fat_lto must be true on a Linux base runtime or omitted")
    if darwin:
        if profile != "base" or rt != entry["version"] or "asan_ubsan" in entry:
            fail("Darwin requires a combined base runtime")
        return {"runtime_requirements": {"features": ["-msan", "-hwasan"]}}
    if environment == "musl" and profile != "base":
        fail("musl requires the base runtime profile")

    # Older ASan packages lack the C++ handlers for combined builds.
    if "asan_ubsan" in entry and (profile != "asan" or entry["asan_ubsan"] != True):
        fail("asan_ubsan must be true on an ASan package or omitted")
    optional = ["ubsan"] if entry.get("asan_ubsan") else []
    features = [f if profile == f else "-" + f for f in _PROFILES if f != "base" and f not in optional] + ["-hwasan"]
    return dict(
        distribution = url,
        compiler_rt_version = rt,
        runtime_profile = profile,
        runtime_requirements = {
            "features": features,
            "stdlib": {target: ["builtin-libc++"]},
            "targets": [target],
            "target_environments": {target: [environment]},
        },
    )

def verify_manifest(entry, manifest):
    """Verify the identity and compatibility claims inside the pinned archive."""
    inputs = manifest.get("inputs")
    if manifest.get("schema_version") != _schema(entry):
        fail("runtime manifest schema_version mismatch")
    if type(inputs) != "dict" or not inputs or not all([_sha256(d) for d in inputs.values()]) or manifest.get("method") not in ["source", "repack"]:
        fail("invalid runtime manifest or missing provenance")
    for field in ["version", "revision", "triple", "compatible_compilers", "profile"]:
        if entry[field] != manifest.get(field):
            fail("runtime manifest mismatch for " + field)
    for field in ["libcxx_abi", "compiler_rt_version", "glibc_version", "musl_version", "asan_ubsan", "fat_lto"]:
        if entry.get(field) != manifest.get(field):
            fail("runtime manifest mismatch for " + field)
    if entry["profile"] == "msan" and manifest["method"] != "source":
        fail("MSan requires an instrumented source build")
    if entry.get("fat_lto") and manifest["method"] != "source":
        fail("FatLTO requires a source build")
    if entry["triple"].endswith("-musl") and manifest["method"] != "source":
        fail("musl requires a source build")

def _darwin_pin(rctx, catalog, target):
    data = load_jsonc(rctx, catalog)
    if data.get("schema_version") == 3:
        entries = release_profiles(data, "darwin").get("base", {})
    else:
        entries = data.get("target_runtimes", {}) if data.get("schema_version") == 1 else {}
    if target != "darwin-aarch64" or target not in entries:
        fail("expected a Darwin AArch64 runtime catalogue")
    return entries[target]

def darwin_runtime_metadata(rctx, metadata, host):
    """Add the Darwin runtime that install_darwin_runtime installs, without downloading it."""
    target = host.os + "-" + host.arch
    pin = _darwin_pin(rctx, rctx.attr.darwin_runtime_catalog, target)
    compiler = ".".join(metadata["package_version"].split(".")[:3])
    policy = runtime_package(pin, target, compiler)
    return dict(metadata, darwin_runtime = pin, runtime_requirements = policy["runtime_requirements"])

def install_darwin_runtime(rctx, metadata):
    """Install compiler-rt at Clang's resource path and libLTO beside it."""
    pin = metadata["darwin_runtime"]
    compiler = ".".join(metadata["package_version"].split(".")[:3])
    _download(rctx, pin, "darwin-runtime")
    verify_manifest(pin, json.decode(rctx.read("darwin-runtime/runtime.json")))
    directory = "lib/clang/" + compiler.split(".")[0] + "/lib/darwin"
    for path in ["lib/libLTO.dylib", "include/sanitizer/asan_interface.h", directory + "/libclang_rt.osx.a", directory + "/libclang_rt.profile_osx.a"] + [
        directory + "/libclang_rt." + san + "_osx_dynamic.dylib"
        for san in ["asan", "lsan", "tsan", "ubsan"]
    ]:
        if not rctx.path("darwin-runtime/" + path).exists:
            fail("Darwin runtime missing " + path)
    for path in ["lib/libLTO.dylib", directory]:
        rctx.symlink(rctx.path("darwin-runtime/" + path), path)
    headers = "lib/clang/" + compiler.split(".")[0] + "/include/sanitizer"

    # Clang resolves directory symlinks before checking umbrella membership.
    # Keep the interface headers inside the resource directory's module map.
    for header in rctx.path("darwin-runtime/include/sanitizer").readdir():
        dest = headers + "/" + header.basename
        if header.basename.endswith(".h") and not rctx.path(dest).exists:
            rctx.file(dest, rctx.read(header), executable = False)

def _standalone_runtime(rctx, entry):
    runtime_package(entry, rctx.attr.target)
    _download(rctx, dict(url = entry["url"], sha256 = entry["sha256"]))
    verify_manifest(entry, json.decode(rctx.read("runtime.json")))
    triple = entry["triple"]
    major = entry.get("compiler_rt_version", entry["version"]).split(".")[0]
    lib = "lib/" + triple + "/"
    crt = "lib/clang/" + major + "/lib/" + triple + "/"
    config = "include/" + triple + "/c++/v1/__config_site"
    required = [
        config,
        "include/c++/v1/__config",
        "include/c++/v1/vector",
        lib + "libc++.a",
        lib + "libc++abi.a",
        lib + "libunwind.a",
        crt + "libclang_rt.builtins.a",
        crt + "libclang_rt.profile.a",
        crt + "clang_rt.crtbegin.o",
        crt + "clang_rt.crtend.o",
    ] + [crt + "libclang_rt." + name + ".a" for name in _PROFILES[entry["profile"]]]
    if entry["profile"] != "base":
        required.append("include/sanitizer/common_interface_defs.h")
    if entry.get("asan_ubsan"):
        required.append(crt + "libclang_rt.ubsan_standalone_cxx.a")
    for path in required:
        if not rctx.path(path).exists:
            fail("missing required runtime file " + path)
    defines = rctx.read(config).splitlines()
    if "#define _LIBCPP_ABI_VERSION 1" not in defines or "#define _LIBCPP_ABI_NAMESPACE __1" not in defines:
        fail("runtime __config_site must declare libc++ ABI 1 with namespace __1")
    major, minor, patch = [int(v) for v in entry["version"].split(".")]
    version = "define _LIBCPP_VERSION {}".format(major * 10000 + minor * 100 + patch)
    if not any([line.lstrip("# ").strip() == version for line in rctx.read("include/c++/v1/__config").splitlines()]):
        fail("libc++ headers do not match runtime version " + entry["version"])
    rctx.template(
        "BUILD.bazel",
        rctx.attr.runtime_template,
        substitutions = {"%{cache_libcxx_modules}": repr(rctx.attr.cache_libcxx_modules)},
        executable = False,
    )
    rctx.file("distribution_metadata.json", json.encode(dict(target = rctx.attr.target, standalone_runtime = entry)))

def _download(rctx, archive, output = ""):
    urls = archive["urls"] if "urls" in archive else [archive["url"]]
    urls = ["file://" + url if url.startswith("/") else url for url in urls]
    rctx.download_and_extract(
        urls,
        sha256 = archive["sha256"],
        stripPrefix = archive.get("strip_prefix", ""),
        output = output,
        auth = get_auth(rctx, urls),
    )

def _combined_runtime(rctx):
    compiler_metadata = rctx.path(rctx.attr.compiler).dirname.get_child("distribution_metadata.json")
    metadata = json.decode(rctx.read(compiler_metadata))
    runtime = metadata.get("target_runtimes", {}).get(rctx.attr.target)
    if not runtime:
        fail("LLVM distribution '{}' has no catalogued runtime for target {}".format(metadata.get("distribution", metadata.get("archive", "")), rctx.attr.target))
    _download(rctx, runtime)
    for output, overlay in runtime["overlays"].items():
        _download(rctx, overlay, output)
    version = runtime["version"]
    major = int(version.split(".")[0])
    rctx.file("BUILD.bazel", rctx.read(rctx.attr.build_template).format(LLVM_VERSION = major if major >= 16 else version))
    rctx.file("distribution_metadata.json", json.encode(dict(runtime, target = rctx.attr.target)))

def _runtime_impl(rctx):
    entry = runtime_entries(rctx).get(rctx.attr.target)
    if entry != None:
        _standalone_runtime(rctx, entry)
    else:
        _combined_runtime(rctx)
    if hasattr(rctx, "repo_metadata"):
        return rctx.repo_metadata(reproducible = True)
    return None

target_runtime_repository = repository_rule(
    implementation = _runtime_impl,
    attrs = {
        "runtime_catalog": attr.label(allow_single_file = True),
        "runtime_variant": attr.string(),
        "catalogue_profile": attr.string(),
        "cache_libcxx_modules": attr.bool(),
        "runtime_template": attr.label(default = Label("//toolchain:BUILD.runtime.tpl")),
        "compiler": attr.label(mandatory = True),
        "target": attr.string(mandatory = True),
        "netrc": attr.string(),
        "auth_patterns": attr.string_dict(),
        "build_template": attr.label(default = Label("//toolchain:BUILD.llvm_repo.tpl")),
    },
)

def _runtime_archive_impl(rctx):
    # Keep the compressed bytes out of normal build inputs. The repository
    # cache can satisfy this download after the runtime was installed.
    target = rctx.attr.target
    if target == "darwin-aarch64":
        pin = _darwin_pin(rctx, rctx.attr.runtime_catalog, target)
    else:
        pin = runtime_entries(rctx)[target]
    runtime_package(pin, target)
    urls = [pin["url"]]
    rctx.download(urls, output = "runtime.tar.zst", sha256 = pin["sha256"], auth = get_auth(rctx, urls))
    catalog = dict(schema_version = _schema(pin), target_runtimes = {target: pin})
    rctx.file("BUILD.bazel", """
load({rule}, "runtime_export")

runtime_export(
    name = "export_runtime",
    archive = "runtime.tar.zst",
    catalogue = {catalogue},
    visibility = ["//visibility:public"],
)
""".format(rule = repr(str(rctx.attr._export_rule)), catalogue = repr(json.encode(catalog))))

runtime_archive_repository = repository_rule(
    implementation = _runtime_archive_impl,
    attrs = {
        "runtime_catalog": attr.label(mandatory = True, allow_single_file = True),
        "runtime_variant": attr.string(),
        "catalogue_profile": attr.string(),
        "target": attr.string(mandatory = True),
        "netrc": attr.string(),
        "auth_patterns": attr.string_dict(),
        "_export_rule": attr.label(default = Label("//toolchain:runtime_export.bzl")),
    },
)
