import copy
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest import mock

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
    def test_catalog_selection_isolates_optional_feeds(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            directory = root / "toolchain/distributions"
            directory.mkdir(parents=True)
            for filename, data in [("github.jsonc", {"_meta": {}}), ("linkers.jsonc", {}), ("hermetic_llvm.jsonc", {"_meta": {}})]:
                (directory / filename).write_text(update.json.dumps(data))
            original_hermetic = (directory / "hermetic_llvm.jsonc").read_text()
            official = [{"tag_name": "llvmorg-23.1.8", "assets": [{"name": "LLVM-23.1.8-Linux-X64.tar.xz", "digest": "sha256:" + "a" * 64}]}]
            feeds = {update.LLVM_RELEASES_URL: official, update.MOLD_RELEASES_URL: [release("3.0.0")]}
            with mock.patch.object(update, "fetch_releases", side_effect=lambda url, token: feeds[url]) as fetch, \
                 mock.patch.object(update, "fetch_json", return_value={"versions": ["3.0.0"]}), \
                 mock.patch.object(update, "format_files"), mock.patch.object(update, "update_goldens") as goldens:
                update.update_catalogs(root, ["llvm", "mold"], None)
            self.assertEqual({call.args[0] for call in fetch.call_args_list}, set(feeds))
            goldens.assert_called_once_with(root)
            self.assertEqual((directory / "hermetic_llvm.jsonc").read_text(), original_hermetic)
            with mock.patch.object(update, "fetch_releases", return_value=[hermetic_release("23.1.6", 1)]) as fetch, \
                 mock.patch.object(update, "fetch_json", side_effect=AssertionError("unselected feed")), \
                 mock.patch.object(update, "format_files"), mock.patch.object(update, "update_goldens") as goldens:
                update.update_catalogs(root, ["hermetic"], None)
            fetch.assert_called_once_with(update.HERMETIC_RELEASES_URL, None)
            goldens.assert_not_called()

    def test_selected_feed_failure_changes_no_catalog(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            directory = root / "toolchain/distributions"
            directory.mkdir(parents=True)
            for filename in ["github.jsonc", "hermetic_llvm.jsonc"]:
                (directory / filename).write_text('{"_meta": {}}\n')
            before = {path: path.read_text() for path in directory.iterdir()}
            def fetch(url, token):
                if url == update.HERMETIC_RELEASES_URL:
                    raise RuntimeError("hermetic checksum conflict")
                return []
            with mock.patch.object(update, "fetch_releases", side_effect=fetch), \
                 mock.patch.object(update, "format_files") as formatting:
                with self.assertRaisesRegex(RuntimeError, "hermetic checksum conflict"):
                    update.update_catalogs(root, ["llvm", "hermetic"], None)
            formatting.assert_not_called()
            self.assertEqual(before, {path: path.read_text() for path in directory.iterdir()})

    def test_catalog_cli_selection(self):
        for arguments, expected in [([], ["llvm", "mold", "hermetic"]), (["--catalog", "llvm", "--catalog", "mold"], ["llvm", "mold"])]:
            with mock.patch.object(update.sys, "argv", ["update_distributions.py", *arguments]), \
                 mock.patch.object(update, "github_token", return_value=None), \
                 mock.patch.object(update, "update_catalogs") as refresh:
                update.main()
            self.assertEqual(refresh.call_args.args[1:], (expected, None))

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

    def test_optional_macos_asset_does_not_replace_linux_assets(self):
        current = release("3.1.0")
        current["assets"].extend([
            {"name": "mold-3.1.0-arm64-macos.tar.gz", "digest": "sha256:" + "b" * 64, "browser_download_url": "https://example/macos"},
            {"name": "mold-3.1.0-aarch64-linux-musl.tar.gz"},
        ])
        platforms = update.collect_mold_catalogue([current], ["3.1.0"])["mold"]["3.1.0"]
        self.assertEqual(set(platforms), {"linux-aarch64", "linux-x86_64", "darwin-aarch64"})
        self.assertEqual(platforms["darwin-aarch64"], {
            "urls": ["https://example/macos"], "sha256": "b" * 64,
            "strip_prefix": "mold-3.1.0-arm64-macos", "binary": "bin/mold",
            "linker_features": ["start_end_lib"],
        })
        current["assets"].pop(0)
        with self.assertRaisesRegex(RuntimeError, "lacks required Linux assets"):
            update.collect_mold_catalogue([current], ["3.1.0"])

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
