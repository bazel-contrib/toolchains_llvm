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
load(":distributions_repo.bzl", "archive_version", "load_distribution_files")
load(":llvm_distributions.bzl", "testing")

_ARCHIVE = "llvm-toolchain-minimal-23.1.6-linux-amd64-musl.tar.zst"
_OLD = "https://example.test/releases/llvm-23.1.6-9/" + _ARCHIVE
_NEW = "https://example.test/releases/llvm-23.1.6-10/" + _ARCHIVE
_META = {
    "package_name": "test-llvm",
    "platforms": {"linux-x86_64": "llvm-toolchain-minimal-{version}-linux-amd64-musl.tar.zst"},
    "strip_prefix": "",
    "runtime_requirements": {"features": ["-asan"]},
    # URL identities bypass templates, even when one exists in the file.
    "base_url": {"": "https://wrong.test/{version}/"},
}
_HOST = struct(os = "linux", arch = "x86_64", dist = struct(name = "linux", version = ""))

def _data(reverse = False):
    entries = [(_OLD, {"sha256": "1" * 64, "package_revision": 9}), (_NEW, {"sha256": "2" * 64, "package_revision": 10})]
    return dict(reversed(entries) if reverse else entries, _meta = _META)

def _rctx(data, distribution = "auto", llvm_version = "23.1.6", sha256 = ""):
    return struct(
        path = lambda label: label,
        read = lambda path: json.encode(data),
        os = struct(name = "linux", arch = "x86_64"),
        attr = struct(
            llvm_version = llvm_version,
            llvm_versions = {"": llvm_version},
            extra_llvm_distribution_files = ["catalogue"],
            extra_llvm_distributions = {},
            use_builtin_llvm_distributions = False,
            llvm_version_allow_prereleases = False,
            exec_os = "linux",
            exec_arch = "x86_64",
            urls = {},
            sha256 = {"": sha256},
            strip_prefix = {},
            distribution = distribution,
            llvm_mirror = "",
            alternative_llvm_sources = [],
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
            asserts.equals(env, revision, entries[identity].metadata["package_revision"])
            asserts.equals(env, _META["runtime_requirements"], entries[identity].metadata["runtime_requirements"])
    return unittest.end(env)

def _selection_test_impl(ctx):
    env = unittest.begin(ctx)
    for reverse in [False, True]:
        data = _data(reverse)
        conventional = "LLVM-23.1.6-Linux-X64.tar.xz"
        conventional_data = {
            identity.replace(_ARCHIVE, conventional): descriptor
            for identity, descriptor in data.items()
            if identity != "_meta"
        }
        conventional_data["_meta"] = {"package_name": "test-llvm"}
        for catalogue, expected in [(data, _NEW), (conventional_data, _NEW.replace(_ARCHIVE, conventional))]:
            entries, _ = _entries(catalogue)
            for selector in ["23.1.6", "latest", "first:major==23"]:
                version, identity, error = testing.required_llvm_release_name(version_or_requirements = selector, all_llvm_distributions = entries, host_info = _HOST, bazel_version = "9.3.3")
                asserts.equals(env, None, error)
                asserts.equals(env, "23.1.6", version, "package revisions are not LLVM prereleases")
                asserts.equals(env, expected, identity, "revision 10 must outrank 9 numerically")
    return unittest.end(env)

def _pin_test_impl(ctx):
    env = unittest.begin(ctx)
    for identity, digest in [(_OLD, "1" * 64), (_NEW, "2" * 64)]:
        for sha256 in ["", digest]:
            urls, sha, strip_prefix, metadata = testing.distribution_urls(_rctx(_data(), distribution = identity, sha256 = sha256))
            asserts.equals(env, [identity], urls)
            asserts.equals(env, digest, sha)
            asserts.equals(env, "", strip_prefix)
            asserts.equals(env, identity, metadata["distribution"])
    urls, sha, _, metadata = testing.distribution_urls(_rctx(_data()), bazel_version = "9.3.3")
    asserts.equals(env, [_NEW], urls)
    asserts.equals(env, "2" * 64, sha)
    asserts.equals(env, 10, metadata["package_revision"])
    return unittest.end(env)

def _collision_test_impl(ctx):
    env = unittest.begin(ctx)
    for data in [
        dict({_OLD: "1" * 64, _NEW: "2" * 64}, _meta = {key: value for key, value in _META.items() if key != "package_name"}),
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
        identity, error = testing.find_llvm_basename_or_error("23.1.6", entries, _HOST, bazel_version = "9.3.3")
        asserts.equals(env, None, identity)
        asserts.true(env, "Multiple configurations" in error)
    return unittest.end(env)

def _families_test_impl(ctx):
    env = unittest.begin(ctx)
    entries, _ = _entries(_data())
    other = "https://another.test/release/" + _ARCHIVE
    entries[other] = struct(version_string = "23.1.6", metadata = dict(_META, platforms = ["linux-x86_64"], package_name = "another-llvm", package_revision = 99))
    identity, error = testing.find_llvm_basename_or_error("23.1.6", entries, _HOST, bazel_version = "9.3.3")
    asserts.equals(env, None, identity)
    asserts.true(env, "Multiple configurations" in error, "revision numbers from unrelated providers are not comparable")
    return unittest.end(env)

def _invalid_impl(ctx):
    data = json.decode(ctx.attr.catalogue)
    testing.distribution_urls(_rctx(data, distribution = ctx.attr.distribution, sha256 = ctx.attr.sha256))
    return []

_invalid = rule(implementation = _invalid_impl, attrs = {"catalogue": attr.string(), "distribution": attr.string(default = _OLD), "sha256": attr.string()})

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

def package_identity_test_suite(name):
    """Preserve all revisions, rank numerically, and pin exact package identities."""
    unittest.suite(name + "_unit", _identity_test, _selection_test, _pin_test, _collision_test, _families_test)
    tests = [name + "_unit"]
    for case, meta, descriptor, identity, sha256, message in [
        ("negative_revision", _META, {"sha256": "1" * 64, "package_revision": -1}, _OLD, "", "nonnegative integer"),
        ("string_revision", _META, {"sha256": "1" * 64, "package_revision": "1"}, _OLD, "", "nonnegative integer"),
        ("boolean_revision", _META, {"sha256": "1" * 64, "package_revision": True}, _OLD, "", "nonnegative integer"),
        ("missing_family", {}, {"sha256": "1" * 64, "package_revision": 1}, _OLD, "", "requires package_name"),
        ("empty_family", dict(_META, package_name = ""), {"sha256": "1" * 64, "package_revision": 1}, _OLD, "", "nonempty string"),
        ("missing_sha", _META, {"package_revision": 1}, _OLD, "", "requires a SHA-256 string"),
        ("unknown_field", _META, {"sha256": "1" * 64, "typo": 1}, _OLD, "", "only sha256 and package_revision"),
        ("wrong_sha", _META, {"sha256": "1" * 64, "package_revision": 1}, _OLD, "2" * 64, "different SHA"),
        ("unqualified_pin", _META, {"sha256": "1" * 64, "package_revision": 1}, _ARCHIVE, "", "complete catalogue identity"),
    ]:
        subject = name + "_" + case + "_subject"
        test = name + "_" + case + "_test"
        _invalid(name = subject, catalogue = json.encode(dict({_OLD: descriptor}, _meta = meta)), distribution = identity, sha256 = sha256, tags = ["manual"])
        _failure_test(name = test, target_under_test = subject, message = message)
        tests.append(test)
    native.test_suite(name = name, tests = tests)
