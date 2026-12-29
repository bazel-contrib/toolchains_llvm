# Copyright 2026 The Bazel Authors.
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#     http://www.apache.org/licenses/LICENSE-2.0
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Release-qualified identities must survive catalog loading and selection."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load(":distributions_repo.bzl", "archive_version", "archive_versions", "compiler_version", "load_distribution_files")
load(":llvm_distributions.bzl", "download_llvm", "required_llvm_version_rctx", "select_hermetic_package", "testing")

_ARCHIVE = "llvm-toolchain-minimal-23.1.6-linux-amd64-musl.tar.zst"
_OLD = "https://example.test/releases/llvm-23.1.6-9/" + _ARCHIVE
_NEW = "https://example.test/releases/llvm-23.1.6-10/" + _ARCHIVE
_META = {
    "platforms": {"linux-x86_64": "llvm-toolchain-minimal-{version}-linux-amd64-musl.tar.zst"},
    "strip_prefix": "",
    "runtime_requirements": {"features": ["-asan"]},
    # URL identities bypass templates, even when one exists in the file.
    "base_url": {"": "https://wrong.test/{version}/"},
}
_HOST = struct(os = "linux", arch = "x86_64", dist = struct(name = "linux", version = ""))

def _data(reverse = False):
    entries = [(_OLD, "1" * 64), (_NEW, "2" * 64)]
    return dict(reversed(entries) if reverse else entries, _meta = _META)

def _mock_download(downloads, urls, **kwargs):
    downloads.append(struct(urls = urls, sha256 = kwargs["sha256"]))
    return struct(sha256 = kwargs["sha256"])

def _rctx(data, distribution = "auto", llvm_version = "23.1.6", sha256 = "", mirror = "", alternatives = [], urls = {}, files = None, downloads = None, toolchain_roots = {}):
    files = {} if files == None else files
    downloads = [] if downloads == None else downloads
    return struct(
        path = lambda label: label,
        read = lambda path: json.encode(data),
        file = lambda path, content: files.update({path: json.decode(content)}),
        download_and_extract = lambda sources, **kwargs: _mock_download(downloads, sources, **kwargs),
        getenv = lambda name, default = None: default,
        os = struct(name = "linux", arch = "x86_64", environ = {}),
        attr = struct(
            name = "package_identity_test",
            llvm_version = llvm_version,
            llvm_versions = {"": llvm_version},
            toolchain_roots = toolchain_roots,
            extra_llvm_distribution_files = ["catalogue"],
            extra_llvm_distributions = {},
            use_builtin_llvm_distributions = False,
            llvm_version_allow_prereleases = False,
            exec_os = "linux",
            exec_arch = "x86_64",
            urls = urls,
            sha256 = sha256 if type(sha256) == "dict" else {"": sha256},
            strip_prefix = {},
            distribution = distribution,
            llvm_mirror = mirror,
            alternative_llvm_sources = alternatives,
            netrc = "",
            auth_patterns = {},
            libclang_rt = {},
            libcxx_url = "",
        ),
    )

def _entries(data):
    entries, urls, metadata = load_distribution_files(_rctx(data), ["catalogue"], with_metadata = True)
    return testing.get_all_llvm_distributions(llvm_distributions = {}, extra_llvm_distributions = entries, parsed_llvm_version = None, metadata = metadata), urls

def _identity_test_impl(ctx):
    env = unittest.begin(ctx)
    for reverse in [False, True]:
        entries, urls = _entries(_data(reverse))
        asserts.equals(env, 2, len(entries))
        asserts.equals(env, {}, urls, "full URL keys bypass base_url")
        for identity, digest, revision in [(_OLD, "1" * 64, 9), (_NEW, "2" * 64, 10)]:
            asserts.equals(env, _ARCHIVE, testing.distribution_basename(identity))
            asserts.equals(env, "23.1.6", archive_version(identity))
            asserts.equals(env, digest, entries[identity].sha256)
            asserts.equals(env, identity, entries[identity].distribution)
            asserts.equals(env, identity, entries[identity].metadata["distribution"])
            asserts.equals(env, "23.1.6." + str(revision), entries[identity].package_version)
            asserts.equals(env, _META["runtime_requirements"], entries[identity].metadata["runtime_requirements"])
    return unittest.end(env)

def _parsing_test_impl(ctx):
    env = unittest.begin(ctx)
    for identity, package, llvm in [
        (_NEW, "23.1.6.10", "23.1.6"),
        ("LLVM-23.1.6.10-Linux-X64.tar.xz", "23.1.6.10", "23.1.6"),
        ("LLVM-23.1.6-10-Linux-X64.tar.xz", "23.1.6.10", "23.1.6"),
        ("clang+llvm-23.1.0-rc2-x86_64-linux-gnu.tar.xz", "23.1.0-rc2", "23.1.0-rc2"),
        ("LLVM-23.1.0.2-rc1-Linux-X64.tar.xz", "23.1.0.2-rc1", "23.1.0-rc1"),
        ("https://example.test/llvm-99.1.0-9/" + _ARCHIVE, "23.1.6", "23.1.6"),
    ]:
        parsed = archive_versions(identity)
        asserts.equals(env, package, parsed.package)
        asserts.equals(env, llvm, parsed.llvm)
        asserts.equals(env, llvm, compiler_version(package))
    return unittest.end(env)

def _selection_test_impl(ctx):
    env = unittest.begin(ctx)
    data = _data()
    data[_NEW.replace("23.1.6", "23.1.8")] = "4" * 64
    data[_NEW.replace("23.1.6", "23.1.0")] = "3" * 64
    for selector, compatible, expected in [
        ("first:major==23", ["23.1.6", "23.1.8"], "23.1.6.10"),
        ("latest:major==23", ["23.1.0", "23.1.6"], "23.1.6.10"),
        ("23.1.6.9", ["23.1.6"], "23.1.6.9"),
        ("latest:major==22", ["23.1.6"], None),
        ("23.1.6", ["23.1.8"], None),
        ("latest", [], None),
    ]:
        package = select_hermetic_package(_rctx(data), "catalogue", _HOST, selector, compatible, "9.3.2")
        asserts.equals(env, expected, package.package_version if package else None)
    for reverse in [False, True]:
        data = _data(reverse)
        conventional_data = {"LLVM-23.1.6.9-Linux-X64.tar.xz": "1" * 64, "LLVM-23.1.6.10-Linux-X64.tar.xz": "2" * 64}
        for catalogue, expected in [(data, _NEW), (conventional_data, "LLVM-23.1.6.10-Linux-X64.tar.xz")]:
            entries, _ = _entries(catalogue)
            for selector in ["23.1.6", "23.1.6.10", "latest", "first:major==23", "latest:>=23.1.6,<23.1.7"]:
                version, identity, error = testing.required_llvm_release_name(version_or_requirements = selector, all_llvm_distributions = entries, host_info = _HOST, bazel_version = "9.3.3")
                asserts.equals(env, None, error)
                asserts.equals(env, "23.1.6", version, "package revisions are not LLVM prereleases")
                asserts.equals(env, expected, identity, "revision 10 must outrank 9 numerically")
            _, identity, error = testing.required_llvm_release_name(version_or_requirements = "23.1.6.9", all_llvm_distributions = entries, host_info = _HOST, bazel_version = "9.3.3")
            asserts.equals(env, None, error)
            asserts.equals(env, _OLD if catalogue == data else "LLVM-23.1.6.9-Linux-X64.tar.xz", identity)
    return unittest.end(env)

def _pin_test_impl(ctx):
    env = unittest.begin(ctx)
    for identity, digest in [(_OLD, "1" * 64), (_NEW, "2" * 64)]:
        for sha256 in ["", digest, "sha256:" + digest, digest.upper()]:
            urls, sha, strip_prefix, metadata = testing.distribution_urls(_rctx(_data(), distribution = identity, sha256 = sha256))
            asserts.equals(env, [identity], urls)
            asserts.equals(env, digest, sha)
            asserts.equals(env, "", strip_prefix)
            asserts.equals(env, identity, metadata["distribution"])
        package = "23.1.6.9" if identity == _OLD else "23.1.6.10"
        asserts.equals(env, "23.1.6", required_llvm_version_rctx(_rctx(_data(), llvm_version = package)), "compiler configuration must not receive the package revision")
        urls, sha, _, metadata = testing.distribution_urls(_rctx(_data(), llvm_version = package), bazel_version = "9.3.3")
        asserts.equals(env, [identity], urls)
        asserts.equals(env, digest, sha)
        asserts.equals(env, package, metadata["package_version"])
    urls, sha, _, metadata = testing.distribution_urls(_rctx(_data()), bazel_version = "9.3.3")
    asserts.equals(env, [_NEW], urls)
    asserts.equals(env, "2" * 64, sha)
    asserts.equals(env, "23.1.6.10", metadata["package_version"])
    return unittest.end(env)

def _collision_test_impl(ctx):
    env = unittest.begin(ctx)
    for data in [
        dict({_OLD: "1" * 64, _OLD + "?other": "2" * 64}, _meta = _META),
        {_OLD: "1" * 64, _NEW: "2" * 64},
    ]:
        entries, _ = _entries(data)
        asserts.equals(env, 2, len(entries), "a shared filename must not overwrite another release")

        # Custom names without platform metadata are not auto-discovered;
        # mapped, unranked rebuilds must remain ambiguous rather than last-win.
        if "_meta" in data:
            identity, error = testing.find_llvm_basename_or_error("23.1.6", entries, _HOST, bazel_version = "9.3.3")
            asserts.equals(env, None, identity)
            asserts.true(env, "Multiple configurations" in error)
    conventional = "LLVM-23.1.6-Linux-X64.tar.xz"
    for first in [conventional, "https://first.test/" + conventional]:
        entries, _ = _entries({first: "1" * 64, "https://second.test/" + conventional: "2" * 64})
        for identity, info in entries.items():
            asserts.equals(env, identity, info.metadata["distribution"], "profiles are optional; archive identity is not")
        identity, error = testing.find_llvm_basename_or_error("23.1.6", entries, _HOST, bazel_version = "9.3.3")
        asserts.equals(env, None, identity)
        asserts.true(env, "Multiple configurations" in error)
    return unittest.end(env)

def _families_test_impl(ctx):
    env = unittest.begin(ctx)
    for other in [_NEW.replace("example.test", "another.test"), _NEW.replace("/llvm-23.", "/other-23.")]:
        entries, _ = _entries(dict({_OLD: "1" * 64, other: "2" * 64}, _meta = _META))
        identity, error = testing.find_llvm_basename_or_error("23.1.6", entries, _HOST, bazel_version = "9.3.3")
        asserts.equals(env, None, identity)
        asserts.true(env, "Multiple configurations" in error, "revision numbers from unrelated providers are not comparable")
    return unittest.end(env)

def _override_test_impl(ctx):
    env = unittest.begin(ctx)
    basename = "LLVM-20.1.8-Linux-X64.tar.xz"
    for identity in [basename, "https://private.test/" + basename]:
        entries = testing.get_all_llvm_distributions(llvm_distributions = {basename: "1" * 64}, extra_llvm_distributions = {identity: "2" * 64}, parsed_llvm_version = None)
        asserts.equals(env, 1, len(entries))
        asserts.equals(env, [identity], entries[identity].filename_index[basename])
        selected, error = testing.find_llvm_basename_or_error("20.1.8", entries, _HOST, bazel_version = "9.3.3")
        asserts.equals(env, None, error)
        asserts.equals(env, identity, selected)
        asserts.equals(env, "2" * 64, entries[selected].sha256)

    # Two user identities must not overwrite each other just because they
    # replace the same bare bundled filename.
    entries = testing.get_all_llvm_distributions(llvm_distributions = {basename: "1" * 64}, extra_llvm_distributions = {"https://one.test/" + basename: "2" * 64, "https://two.test/" + basename: "3" * 64}, parsed_llvm_version = None)
    asserts.equals(env, 2, len(entries))
    _, error = testing.find_llvm_basename_or_error("20.1.8", entries, _HOST, bazel_version = "9.3.3")
    asserts.true(env, "Multiple configurations" in error)
    return unittest.end(env)

def _compression_test_impl(ctx):
    env = unittest.begin(ctx)
    for conventional in [True, False]:
        # Include the legacy prefix/first-stem discovery path as well.
        stem = "LLVM-23.1.6.{revision}-Linux-X64" if conventional else "clang+llvm-23.1.6.{revision}-x86_64-linux-gnu-ubuntu-24.04"
        host = _HOST if conventional else struct(os = "linux", arch = "x86_64", dist = struct(name = "unknown", version = ""))
        for old_suffix, new_suffix in [(".tar.xz", ".tar.zst"), (".tar.zst", ".tar.xz")]:
            old = stem.format(revision = 9) + old_suffix
            new = stem.format(revision = 10) + new_suffix
            for reverse in [False, True]:
                data = [(old, "1" * 64), (new, "2" * 64)]
                entries, _ = _entries(dict(reversed(data) if reverse else data))
                for selection, expected in [("23.1.6.9", old), ("23.1.6.10", new), ("23.1.6", new), ("latest", new), ("first:major==23", new)]:
                    _, selected, error = testing.required_llvm_release_name(version_or_requirements = selection, all_llvm_distributions = entries, host_info = host, bazel_version = "9.3.3")
                    asserts.equals(env, None, error, selection)
                    asserts.equals(env, expected, selected, selection)
                expected = old if old_suffix == ".tar.xz" else new
                selected, error = testing.find_llvm_basename_or_error("23.1.6", entries, host, bazel_version = "8.6.0")
                asserts.equals(env, None, error)
                asserts.equals(env, expected, selected, "older Bazel chooses the highest compatible revision")
    stem = "LLVM-23.1.6.10-Linux-X64"
    entries, _ = _entries({stem + ".tar.xz": "1" * 64, stem + ".tar.gz": "2" * 64, stem + ".tar.zst": "3" * 64})
    for bazel_version, expected in [("8.6.0", ".tar.xz"), ("9.3.3", ".tar.zst")]:
        selected, error = testing.find_llvm_basename_or_error("23.1.6.10", entries, _HOST, bazel_version = bazel_version)
        asserts.equals(env, None, error)
        asserts.equals(env, stem + expected, selected)
    return unittest.end(env)

def _mirror_test_impl(ctx):
    env = unittest.begin(ctx)
    for package, identity, digest in [("23.1.6.9", _OLD, "1" * 64), ("23.1.6.10", _NEW, "2" * 64)]:
        rctx = _rctx(_data(), llvm_version = package, mirror = "https://mirror.test", alternatives = ["https://alternative.test/{package_version}/{basename}?llvm={llvm_version}"])
        urls, sha, _, metadata = testing.distribution_urls(rctx, bazel_version = "9.3.3")
        asserts.equals(env, ["https://mirror.test/" + package + "/" + _ARCHIVE, "https://alternative.test/" + package + "/" + _ARCHIVE + "?llvm=23.1.6", identity], urls)
        asserts.equals(env, digest, sha)
        asserts.equals(env, identity, metadata["distribution"], "download mirrors must not replace the canonical identity")
        mirror = "https://private.test/" + _ARCHIVE
        for explicit in ["auto", identity]:
            files = {}
            downloads = []
            rctx = _rctx(_data(), llvm_version = package, distribution = explicit, sha256 = digest, urls = {"": [mirror]}, files = files, downloads = downloads)
            download_llvm(rctx)
            metadata = files["distribution_metadata.json"]
            asserts.equals(env, identity, metadata["distribution"])
            asserts.equals(env, package, metadata["package_version"])
            asserts.equals(env, _META["runtime_requirements"], metadata["runtime_requirements"])
            asserts.equals(env, _ARCHIVE, metadata["archive"])
            asserts.equals(env, digest, downloads[0].sha256)
            asserts.equals(env, [mirror], downloads[0].urls)

        # Mirror policy follows proven bytes, not the unused distribution hint.
        metadata, sha = testing.explicit_distribution_metadata(_rctx(_data(), distribution = identity, llvm_version = package), ["https://private.test/download"], digest)
        asserts.equals(env, identity, metadata["distribution"])
        asserts.equals(env, digest, sha)
        metadata, sha = testing.explicit_distribution_metadata(_rctx(_data(), llvm_version = package), ["https://private.test/download"], digest)
        asserts.equals(env, identity, metadata["distribution"], "checksum association also works when a mirror renames the archive")
        asserts.equals(env, _META["runtime_requirements"], metadata["runtime_requirements"])
        asserts.equals(env, "23.1.6", required_llvm_version_rctx(_rctx(_data(), distribution = identity, llvm_version = "getenv(PIN, " + package + ")")))
    metadata, sha = testing.explicit_distribution_metadata(_rctx({}), ["https://private.test/custom-archive.tar.xz"], "3" * 64)
    asserts.equals(env, "3" * 64, sha)
    asserts.equals(env, {"distribution": "https://private.test/custom-archive.tar.xz"}, metadata)
    return unittest.end(env)

def _signed_url_test_impl(ctx):
    env = unittest.begin(ctx)
    plain = archive_versions(_NEW)
    for suffix in ["?token=ab", "?token=a/b", "#fragment/a", "?token=/llvm-23.1.6-99/fake#part/a", "?token=23.1.6/a#23.1.6/b"]:
        identity = _NEW + suffix
        version = archive_versions(identity)
        asserts.equals(env, "23.1.6.10", version.package)
        asserts.equals(env, "23.1.6", version.llvm)
        asserts.equals(env, plain.filename, version.filename)
        asserts.equals(env, plain.family + suffix, version.family, "URL parameters remain verbatim; only real path versions are normalized")
        data = dict({identity: "2" * 64}, _meta = _META)
        urls, sha, _, metadata = testing.distribution_urls(_rctx(data, llvm_version = "23.1.6.10"), bazel_version = "9.3.3")
        asserts.equals(env, [identity], urls)
        asserts.equals(env, "2" * 64, sha)
        asserts.equals(env, identity, metadata["distribution"])
    return unittest.end(env)

def _distribution_mirror_test_impl(ctx):
    env = unittest.begin(ctx)
    mirror = "https://private.test/" + _ARCHIVE + "?token=a/b"
    data = dict(_data(), _meta = dict(_META, target_runtimes = {"linux-x86_64": _NEW}))
    data[_NEW.replace("23.1.6", "24.1.0")] = "3" * 64
    for selection in ["23.1.6", "23.1.6.9", "getenv(PIN, 23.1.6.9)", "latest"]:
        files = {}
        downloads = []
        rctx = _rctx(data, distribution = mirror, llvm_version = selection, sha256 = "1" * 64, files = files, downloads = downloads)
        asserts.equals(env, "23.1.6", required_llvm_version_rctx(rctx), "configuration follows the mirrored compiler, not the newest unrelated catalogue entry")
        download_llvm(rctx)
        metadata = files["distribution_metadata.json"]
        asserts.equals(env, _OLD, metadata["distribution"], "the canonical catalogue identity survives relocation")
        asserts.equals(env, "23.1.6.9", metadata["package_version"])
        asserts.equals(env, _META["runtime_requirements"], metadata["runtime_requirements"])
        asserts.equals(env, _NEW, metadata["target_runtimes"]["linux-x86_64"]["distribution"])
        asserts.equals(env, "2" * 64, metadata["target_runtimes"]["linux-x86_64"]["sha256"])
        asserts.equals(env, [mirror], downloads[0].urls)
        asserts.equals(env, "1" * 64, downloads[0].sha256)
    return unittest.end(env)

def _urls_precedence_test_impl(ctx):
    env = unittest.begin(ctx)
    for key in ["", "linux-x86_64"]:
        for identity, fallback, digest, package in [(_OLD, _NEW, "1" * 64, "23.1.6.9"), (_NEW, _OLD, "2" * 64, "23.1.6.10")]:
            for hint in ["22.1.8", "getenv(PIN, 22.1.8)", "getenv(UNUSED)"]:
                files = {}
                downloads = []
                rctx = _rctx(_data(), distribution = fallback, llvm_version = hint, urls = {key: [identity]}, sha256 = {key: digest}, mirror = "https://unused.test", files = files, downloads = downloads)
                asserts.equals(env, "23.1.6", required_llvm_version_rctx(rctx), "configuration uses the selected archive, not the overridden hint")
                download_llvm(rctx)
                asserts.equals(env, [identity], downloads[0].urls)
                asserts.equals(env, digest, downloads[0].sha256)
                metadata = files["distribution_metadata.json"]
                asserts.equals(env, identity, metadata["distribution"])
                asserts.equals(env, package, metadata["package_version"])
                asserts.equals(env, _META["runtime_requirements"], metadata["runtime_requirements"])

    # A checksum-pinned private archive may deliberately differ from every
    # catalogue entry, even if its filename matches. It owns its configuration.
    mirror = "https://private.test/" + _ARCHIVE
    files = {}
    downloads = []
    rctx = _rctx(_data(), distribution = _OLD, llvm_version = "getenv(PIN, 23.1.6.999)", urls = {"": [mirror]}, sha256 = "3" * 64, files = files, downloads = downloads)
    asserts.equals(env, "23.1.6", required_llvm_version_rctx(rctx))
    download_llvm(rctx)
    asserts.equals(env, mirror, files["distribution_metadata.json"]["distribution"])
    asserts.equals(env, "3" * 64, downloads[0].sha256)
    asserts.equals(env, {}, files["distribution_metadata.json"].get("runtime_requirements", {}))

    # An override for a different host must not affect selection or validate an
    # unused checksum. Explicit roots bypass archive selection entirely.
    files = {}
    downloads = []
    rctx = _rctx(_data(), distribution = _OLD, llvm_version = "getenv(PIN, 23.1.6.9)", urls = {"darwin-aarch64": [_NEW]}, sha256 = {"darwin-aarch64": "invalid"}, files = files, downloads = downloads)
    asserts.equals(env, "23.1.6", required_llvm_version_rctx(rctx))
    download_llvm(rctx)
    asserts.equals(env, [_OLD], downloads[0].urls)
    asserts.equals(env, "1" * 64, downloads[0].sha256)
    rctx = _rctx(_data(), llvm_version = "22.1.8", urls = {"": [_NEW]}, toolchain_roots = {"": "/manual/llvm"})
    asserts.equals(env, "22.1.8", required_llvm_version_rctx(rctx), "inactive archive URLs must not describe manual roots")
    return unittest.end(env)

def _invalid_impl(ctx):
    data = json.decode(ctx.attr.catalogue)
    rctx = _rctx(data, distribution = ctx.attr.distribution, llvm_version = ctx.attr.version, sha256 = ctx.attr.sha256)
    if ctx.attr.url:
        testing.explicit_distribution_metadata(rctx, [ctx.attr.url], ctx.attr.sha256)
    else:
        testing.distribution_urls(rctx, bazel_version = "9.3.3")
    return []

_invalid = rule(implementation = _invalid_impl, attrs = {"catalogue": attr.string(), "distribution": attr.string(default = _OLD), "version": attr.string(default = "23.1.6"), "sha256": attr.string(), "url": attr.string()})

def _failure_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.message)
    return analysistest.end(env)

_failure_test = analysistest.make(_failure_impl, expect_failure = True, attrs = {"message": attr.string()})
_identity_test = unittest.make(_identity_test_impl)
_selection_test = unittest.make(_selection_test_impl)
_pin_test = unittest.make(_pin_test_impl)
_collision_test = unittest.make(_collision_test_impl)
_families_test = unittest.make(_families_test_impl)
_parsing_test = unittest.make(_parsing_test_impl)
_override_test = unittest.make(_override_test_impl)
_compression_test = unittest.make(_compression_test_impl)
_mirror_test = unittest.make(_mirror_test_impl)
_signed_url_test = unittest.make(_signed_url_test_impl)
_distribution_mirror_test = unittest.make(_distribution_mirror_test_impl)
_urls_precedence_test = unittest.make(_urls_precedence_test_impl)

def package_identity_test_suite(name):
    """Preserve all revisions, rank numerically, and pin exact package identities."""
    unittest.suite(name + "_unit", _identity_test, _parsing_test, _selection_test, _pin_test, _collision_test, _families_test, _override_test, _compression_test, _mirror_test, _signed_url_test, _distribution_mirror_test, _urls_precedence_test)
    tests = [name + "_unit"]
    for case, descriptor, identity, version, sha256, message in [
        ("too_many_components", "1" * 64, "auto", "23.1.6.2.1", "", "at most four numeric"),
        ("bad_component", "1" * 64, "auto", "23.1.6.no", "", "at most four numeric"),
        ("missing_revision", "1" * 64, "auto", "23.1.6.8", "", "No matching config"),
        ("mismatched_pin", "1" * 64, _OLD, "23.1.6.10", "", "does not match requested"),
        ("environment_pin_mismatch", "1" * 64, _OLD, "getenv(PIN, 23.1.6.10)", "", "does not match requested"),
        ("compiler_pin_mismatch", "1" * 64, _OLD, "23.1.5", "1" * 64, "does not match requested"),
        ("selector_pin_mismatch", "1" * 64, _OLD, "latest:major==22", "", "does not match requested"),
        ("distribution_mirror_mismatch", "1" * 64, "https://private.test/" + _ARCHIVE, "23.1.6.10", "1" * 64, "does not match requested"),
        ("wrong_sha", "1" * 64, _OLD, "23.1.6", "2" * 64, "different SHA"),
        ("unqualified_pin", "1" * 64, _ARCHIVE, "23.1.6", "", "complete catalogue identity"),
        ("checksum_type", {}, "auto", "23.1.6", "", "checksums must be strings"),
    ]:
        subject = name + "_" + case + "_subject"
        test = name + "_" + case + "_test"
        _invalid(name = subject, catalogue = json.encode(dict({_OLD: descriptor}, _meta = _META)), distribution = identity, version = version, sha256 = sha256, tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = message)
        tests.append(test)
    mirror = "https://private.test/" + _ARCHIVE
    for case, data, distribution, version, url, sha, message in [
        ("unverified_mirror", _data(), "auto", "23.1.6", mirror, "", "Cannot associate explicit archive"),
        ("changed_identity_sha", _data(), _OLD, "23.1.6", _OLD, "3" * 64, "differs from its catalogue identity"),
        ("invalid_mirror_sha", _data(), "auto", "23.1.6", mirror, "z" * 64, "64 hex characters"),
        ("ambiguous_mirror", dict({_OLD: "1" * 64, _NEW: "1" * 64}, _meta = _META), "auto", "23.1.6", mirror, "1" * 64, "Ambiguous catalogue identity"),
    ]:
        subject = name + "_" + case + "_subject"
        test = name + "_" + case + "_test"
        _invalid(name = subject, catalogue = json.encode(data), distribution = distribution, version = version, url = url, sha256 = sha, tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = message)
        tests.append(test)
    native.test_suite(name = name, tests = tests)
