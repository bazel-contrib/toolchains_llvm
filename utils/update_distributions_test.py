import copy
import importlib.util
from pathlib import Path
import unittest

spec = importlib.util.spec_from_file_location("update", Path(__file__).with_name("update_distributions.py"))
update = importlib.util.module_from_spec(spec)
spec.loader.exec_module(update)


def release(version, digest="a" * 64):
    return {"tag_name": "v" + version, "draft": False, "prerelease": False, "assets": [
        {"name": f"mold-{version}-{arch}-linux.tar.gz", "digest": "sha256:" + digest, "browser_download_url": f"https://example/{version}/{arch}"}
        for arch in ["aarch64", "x86_64"]
    ]}


def hermetic_release(version, revision, digest="a" * 64):
    tag = "llvm-" + version + (f"-{revision}" if revision is not None else "")
    names = [f"llvm-toolchain-minimal-{version}-{platform}.tar.zst" for platform in [
        "darwin-amd64", "darwin-arm64", "linux-amd64-musl", "linux-arm64-musl",
    ]]
    return {"tag_name": tag, "draft": False, "prerelease": False, "assets": [
        {"name": name, "digest": "sha256:" + digest,
         "browser_download_url": f"https://github.com/hermeticbuild/hermetic-llvm/releases/download/{tag}/{name}"}
        for name in names
    ]}


class UpdateTest(unittest.TestCase):
    def test_hermetic_revisions_retain_distinct_full_identities(self):
        old = hermetic_release("23.1.6", 9, "a" * 64)
        new = hermetic_release("23.1.6", 10, "b" * 64)
        existing = update.collect_hermetic_catalogue([old], {"_meta": {"strip_prefix": ""}})
        original = copy.deepcopy(existing)
        catalogue = update.collect_hermetic_catalogue([new], existing)
        self.assertEqual(existing, original)
        self.assertEqual(len(catalogue) - 1, 8)
        for asset in old["assets"]:
            self.assertEqual(catalogue[asset["browser_download_url"]], "a" * 64)
        for asset in new["assets"]:
            self.assertEqual(catalogue[asset["browser_download_url"]], "b" * 64)
        self.assertEqual(catalogue["_meta"], original["_meta"])
        self.assertEqual(catalogue, update.collect_hermetic_catalogue([new, old], existing))
        self.assertEqual(catalogue, update.collect_hermetic_catalogue([old, new], catalogue))

    def test_hermetic_checksums_are_required_and_immutable(self):
        good = hermetic_release("23.1.6", 1)
        existing = update.collect_hermetic_catalogue([good], {"_meta": {}})
        for digest in ["", "not-a-sha"]:
            with self.assertRaisesRegex(RuntimeError, "lacks a GitHub SHA-256"):
                update.collect_hermetic_catalogue([hermetic_release("23.1.6", 2, digest)], existing)
        with self.assertRaisesRegex(RuntimeError, "checksum changed"):
            update.collect_hermetic_catalogue([hermetic_release("23.1.6", 1, "b" * 64)], existing)

    def test_hermetic_selects_supported_stable_compiler_assets(self):
        stable = hermetic_release("23.1.8", 1)
        legacy = hermetic_release("23.1.6", None)
        draft = dict(hermetic_release("23.1.8", 2), draft=True)
        prerelease = dict(hermetic_release("23.1.8", 3), prerelease=True)
        older_major = hermetic_release("22.1.8", 5)
        unsupported = hermetic_release("23.1.8", 4)
        for asset in unsupported["assets"]:
            asset["name"] = asset["name"].replace(".tar.zst", "-resource-dir.tar.zst")
        catalogue = update.collect_hermetic_catalogue(
            [stable, legacy, draft, prerelease, older_major, unsupported, {"tag_name": "0.9.0"}], {"_meta": {}},
        )
        self.assertEqual(len(catalogue) - 1, 8)
        self.assertEqual(
            set(catalogue) - {"_meta"},
            {asset["browser_download_url"] for release in [stable, legacy] for asset in release["assets"]},
        )
        self.assertEqual(
            update.render_hermetic_jsonc(catalogue),
            update.render_hermetic_jsonc(update.collect_hermetic_catalogue([legacy, stable], catalogue)),
        )

    def test_llvm_catalogue_keeps_all_compressions_and_checksums(self):
        expected = {
            "LLVM-23.1.2-Linux-X64.tar." + suffix: format(index, "064x")
            for index, suffix in enumerate(["xz", "zst", "gz"], start=1)
        }
        releases = [{
            "tag_name": "llvmorg-23.1.2",
            "draft": False,
            "assets": [
                {"name": name, "digest": "sha256:" + digest}
                for name, digest in expected.items()
            ],
        }]
        entries = update.collect_llvm_entries(releases, {})
        self.assertEqual(
            {name: digest for _, name, digest in entries},
            expected,
        )

    def test_latest_three_plus_bcr(self):
        releases = [release(v) for v in ["2.42.1", "2.42.0", "2.41.0", "2.40.4"]]
        self.assertEqual(update.selected_mold_versions(releases, "2.40.4"), ["2.42.1", "2.42.0", "2.41.0", "2.40.4"])

    def test_bcr_is_deduplicated(self):
        releases = [release(v) for v in ["2.42.1", "2.42.0", "2.41.0"]]
        self.assertEqual(update.selected_mold_versions(releases, "2.41.0"), ["2.42.1", "2.42.0", "2.41.0"])

    def test_retains_versions_outside_refresh_selection(self):
        # Previously catalogued versions need not still appear in the API.
        old_versions = ["2.9.0", "2.40.4", "2.41.0"]
        existing = update.collect_mold_catalogue(
            [release(v) for v in old_versions], old_versions,
        )
        releases = [release(v) for v in ["3.0.0", "2.42.1", "2.42.0", "2.40.5"]]
        # Advancing BCR must not remove its previously catalogued version either.
        versions = update.selected_mold_versions(releases, "2.40.5")
        catalogue = update.collect_mold_catalogue(releases, versions, existing)
        self.assertEqual(
            list(catalogue["mold"]),
            ["3.0.0", "2.42.1", "2.42.0", "2.41.0", "2.40.5", "2.40.4", "2.9.0"],
        )
        for version in old_versions:
            self.assertEqual(catalogue["mold"][version], existing["mold"][version])

    def test_retains_other_linkers_and_platforms_without_mutating_input(self):
        existing = update.collect_mold_catalogue([release("3.0.0")], ["3.0.0"])
        entry = copy.deepcopy(existing["mold"]["3.0.0"]["linux-x86_64"])
        existing["mold"]["3.0.0"]["linux-riscv64"] = entry
        existing["other_linker"] = {"1.0.0": {"linux-x86_64": entry}}
        original = copy.deepcopy(existing)
        releases = [release("3.0.0", "b" * 64)]
        catalogue = update.collect_mold_catalogue(releases, ["3.0.0"], existing)
        self.assertEqual(catalogue["other_linker"], original["other_linker"])
        self.assertEqual(catalogue["mold"]["3.0.0"]["linux-riscv64"], entry)
        self.assertEqual(catalogue["mold"]["3.0.0"]["linux-x86_64"]["sha256"], "b" * 64)
        self.assertEqual(existing, original)
        self.assertEqual(
            update.render_linkers_jsonc(catalogue),
            update.render_linkers_jsonc(update.collect_mold_catalogue(releases, ["3.0.0"], catalogue)),
        )

    def test_existing_catalogue_does_not_mask_missing_digest(self):
        existing = update.collect_mold_catalogue([release("2.42.1")], ["2.42.1"])
        with self.assertRaisesRegex(RuntimeError, "lacks a GitHub SHA-256"):
            update.collect_mold_catalogue([release("2.42.1", "")], ["2.42.1"], existing)

    def test_digest_is_required(self):
        with self.assertRaisesRegex(RuntimeError, "lacks a GitHub SHA-256"):
            update.collect_mold_catalogue([release("2.42.1", "")], ["2.42.1"])

    def test_catalogue_platforms_and_determinism(self):
        catalogue = update.collect_mold_catalogue([release("2.42.1")], ["2.42.1"])
        self.assertEqual(set(catalogue["mold"]["2.42.1"]), {"linux-aarch64", "linux-x86_64"})
        self.assertEqual(
            catalogue["mold"]["2.42.1"]["linux-x86_64"]["linker_features"],
            ["start_end_lib"],
        )
        self.assertEqual(update.render_linkers_jsonc(catalogue), update.render_linkers_jsonc(catalogue))


if __name__ == "__main__":
    unittest.main()
