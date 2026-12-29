"""Offline checks of the workflow-to-catalogue handoff."""

import json
from pathlib import Path
import tempfile
import unittest

from runtime_catalogues import ARCHES, DOWNLOAD, SANITIZERS, collect, release_notes, sha256, write_index, write_json

TAG = "llvm-runtimes-23.1.8-20261228"


class RuntimeCataloguesTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.version = "23.1.8"
        self.assets = {}
        for arch in ARCHES:
            for libc, profile in [
                *((f"glibc-{v}", p) for v in ["2.28", "2.39"] for p in ("base", "asan", "msan", "tsan", "ubsan")),
                ("musl-1.2.6", "base"),
            ]:
                target = "linux-" + arch
                folder = self.root / f"llvm-runtime-{arch}-{libc}-{profile}"
                folder.mkdir()
                abi = "musl" if libc.startswith("musl") else "gnu"
                triple = f"{arch}-unknown-linux-{abi}"
                revision = 2 if profile == "msan" else 1
                stem = f"llvm-runtime-{self.version}-{arch}-linux-{libc}-{profile}-r{revision}"
                archive = folder / (stem + ".tar.zst")
                pin = folder / (stem + ".json")
                archive.write_bytes(stem.encode())
                entry = dict(profile=profile, revision=revision, version=self.version, triple=triple,
                             sha256=sha256(archive), url=f"{DOWNLOAD}/{TAG}/{archive.name}",
                             compatible_compilers=[self.version], libcxx_abi=1)
                if profile == "asan":
                    entry["asan_ubsan"] = True
                if profile == "base":
                    entry["fat_lto"] = True
                family, baseline = libc.split("-")
                entry[family + "_version"] = baseline
                write_json(pin, dict(schema_version=2, target_runtimes={target: entry}))
                for file in (pin, archive):
                    self.assets[file.name] = "sha256:" + sha256(file)

    def test_index_retains_older_releases_and_excludes_sanitizers(self):
        for name, profile in [("23.1.5-darwin", "base"), ("23.1.8-linux-glibc-2.28", "base"),
                              ("23.1.8-linux-glibc-2.28-asan", "asan")]:
            write_json(self.root / (name + ".json"), {"target_runtimes": {"platform": {"profile": profile}}})
        self.assertEqual(json.loads(write_index(self.root).read_text()),
                         ["23.1.5-darwin.json", "23.1.8-linux-glibc-2.28.json"])

    def test_separate_abis_and_sanitizers(self):
        catalogs = collect(self.root, self.version, self.assets, TAG)
        self.assertEqual(len(catalogs), 11)
        self.assertNotIn("sanitizer_catalogs", catalogs["23.1.8-linux-musl-1.2.6.json"])
        for name in ("linux-glibc-2.28", "linux-glibc-2.39"):
            base = catalogs[f"23.1.8-{name}.json"]
            self.assertEqual(set(base["sanitizer_catalogs"]), set(SANITIZERS))
            for feature, filename in base["sanitizer_catalogs"].items():
                pins = catalogs[filename]["target_runtimes"]
                self.assertEqual({p["glibc_version"] for p in pins.values()}, {name.split("-")[-1]})
                self.assertEqual(set(pins), {"linux-x86_64", "linux-aarch64"})
                self.assertEqual({p["profile"] for p in pins.values()}, {feature})

    def test_release_table_covers_verified_downloads(self):
        catalogs = collect(self.root, self.version, self.assets, TAG)
        title, body = release_notes(catalogs, self.version, "2026-12-28T10:20:11Z", 1234)
        self.assertEqual(title, "LLVM 23.1.8 Linux runtimes (2026-12-28)")
        self.assertIn("actions/runs/1234", body)
        self.assertIn("runtimes:23.1.8-linux-glibc-2.28.json", body)
        self.assertIn("--features=asan --features=ubsan", body)
        for name in self.assets:
            self.assertEqual(body.count("/" + name + ")"), 1)

    def test_combined_release(self):
        folder = self.root / "llvm-runtime-aarch64-darwin-base"
        folder.mkdir()
        pin = folder / "llvm-runtime-23.1.5-aarch64-apple-darwin-r1.json"
        archive = pin.with_suffix(".tar.zst")
        archive.write_bytes(b"darwin")
        entry = dict(version="23.1.5", triple="aarch64-apple-darwin", revision=1, profile="base",
                     compatible_compilers=["23.1.5", self.version], sha256=sha256(archive),
                     url=f"{DOWNLOAD}/{TAG}/{archive.name}")
        write_json(pin, dict(schema_version=1, target_runtimes={"darwin-aarch64": entry}))
        for file in (pin, archive):
            self.assets[file.name] = "sha256:" + sha256(file)
        catalogs = collect(self.root, self.version, self.assets, TAG)
        self.assertEqual(catalogs["23.1.5-darwin.json"]["target_runtimes"]["darwin-aarch64"], entry)
        title, body = release_notes(catalogs, self.version, "2026-12-29T10:20:11Z", 1234)
        self.assertIn("Linux and macOS", title)
        self.assertIn("FatLTO", body)
        for name in self.assets:
            self.assertEqual(body.count("/" + name + ")"), 1)
        pin.unlink()
        with self.assertRaisesRegex(ValueError, "one runtime catalogue"):
            collect(self.root, self.version, self.assets, TAG)

    def test_missing_public_asset(self):
        self.assets.pop(next(iter(self.assets)))
        with self.assertRaisesRegex(ValueError, "public asset"):
            collect(self.root, self.version, self.assets, TAG)

    def test_require_mixed_asan(self):
        pin = next((self.root / "llvm-runtime-x86_64-glibc-2.28-asan").glob("*.json"))
        meta = json.loads(pin.read_text())
        del meta["target_runtimes"]["linux-x86_64"]["asan_ubsan"]
        write_json(pin, meta)
        self.assets[pin.name] = "sha256:" + sha256(pin)
        with self.assertRaisesRegex(ValueError, "runtime identity"):
            collect(self.root, self.version, self.assets, TAG)

    def test_conflicting_bundle(self):
        pin = next((self.root / "llvm-runtime-aarch64-glibc-2.39-msan").glob("*.json"))
        meta = json.loads(pin.read_text())
        meta["target_runtimes"]["linux-aarch64"]["profile"] = "base"
        write_json(pin, meta)
        self.assets[pin.name] = "sha256:" + sha256(pin)
        with self.assertRaisesRegex(ValueError, "runtime identity"):
            collect(self.root, self.version, self.assets, TAG)

    def test_conflicting_glibc(self):
        pin = next((self.root / "llvm-runtime-x86_64-glibc-2.28-base").glob("*.json"))
        meta = json.loads(pin.read_text())
        meta["target_runtimes"]["linux-x86_64"]["glibc_version"] = "2.39"
        write_json(pin, meta)
        self.assets[pin.name] = "sha256:" + sha256(pin)
        with self.assertRaisesRegex(ValueError, "runtime identity"):
            collect(self.root, self.version, self.assets, TAG)

    def test_missing_artifact(self):
        next(self.root.glob("*/*.json")).unlink()
        with self.assertRaisesRegex(ValueError, "one runtime catalogue"):
            collect(self.root, self.version, self.assets, TAG)


if __name__ == "__main__":
    unittest.main()
