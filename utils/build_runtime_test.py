"""Offline regression tests for independent runtime production."""

import contextlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest import mock

import build_runtime as runtime


TRIPLE = "x86_64-unknown-linux-gnu"
VERSION = "23.1.8"


class RuntimeTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.output = self.root / "out"

    def run_updater(self, *args):
        argv = ["runtime", "--version", VERSION, "--output", str(self.output),
                "--distdir", str(self.root), *args]
        with mock.patch.object(sys, "argv", argv), contextlib.redirect_stdout(io.StringIO()):
            runtime.main()

    def test_reject_invalid_selection_before_fetching(self):
        for args in (
            ["--triple", runtime.DARWIN, "--profile", "asan"],
            ["--triple", runtime.DARWIN, "--from-source", "--compiler-package", "23.1.8.1"],
            ["--triple", runtime.DARWIN, "--compiler-rt-version", "23.1.6"],
            ["--profile", "msan"],
            ["--fat-lto"],
            ["--from-source", "--compiler-package", "23.1.8.1", "--fat-lto", "--profile", "asan"],
            ["--revision", "0"],
            ["--glibc-version", "2.36"],
            ["--glibc-version", "2.40", "--from-source", "--compiler-package", "23.1.8.1"],
            ["--glibc-version", "2.39", "--triple", "x86_64-unknown-linux-musl",
             "--from-source", "--compiler-package", "23.1.8.1"],
            ["--compatible-compiler", "latest"],
            ["--compatible-compiler", "24.1.0"],
            ["--from-source"],
            ["--compiler-package", "23.1.8.1"],
            ["--from-source", "--compiler-package", "23.1.8"],
            ["--triple", "x86_64-unknown-linux-musl"],
            ["--triple", "aarch64-unknown-linux-musl", "--from-source", "--compiler-package", "23.1.8.1", "--profile", "asan"],
        ):
            with self.subTest(args=args), self.assertRaises(SystemExit), contextlib.redirect_stderr(io.StringIO()):
                self.run_updater(*args)

    def test_fat_lto_checks_each_member(self):
        fat = "File: libc++.a(a.o)\n .text PROGBITS\n .llvm.lto PROGBITS\n"
        for sections in (fat, fat + fat.replace(".llvm.lto", ".data"), fat + fat.replace(".text", ".data")):
            with mock.patch.object(subprocess, "check_output", side_effect=["a.o\nb.o\n", sections]):
                with self.assertRaisesRegex(ValueError, "FatLTO"):
                    runtime.check_fat_lto(self.root, self.root / "libc++.a")
        with mock.patch.object(subprocess, "check_output", side_effect=["a.o\nb.o\n", fat + fat]):
            runtime.check_fat_lto(self.root, self.root / "libc++.a")

    def test_cached_input_is_verified(self):
        path = self.root / "input"
        path.write_text("first")
        digest = runtime.sha256(path)
        url = "https://example.test/input"
        self.assertEqual(runtime.download(url, digest, self.root), path)
        path.write_text("modified")
        with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
            runtime.download(url, digest, self.root)

    def test_glibc_sysroot_pins_and_loader(self):
        for version in ("2.28", "2.36", "2.39"):
            for arch in runtime.ARCHES:
                with self.subTest(version=version, arch=arch):
                    dest = self.root / (version + arch)

                    def extract(cmd, check):
                        self.assertEqual(cmd, ["dpkg-deb", "--extract", "archive", dest])
                        self.assertTrue(check)
                        if not (dest / "usr").exists():
                            (dest / "usr/lib").mkdir(parents=True)
                            (dest / "lib64").mkdir()
                            (dest / "lib64/loader").symlink_to("/usr/lib/loader")

                    fetch = mock.Mock(return_value="archive")
                    with mock.patch.object(subprocess, "run", side_effect=extract):
                        runtime.glibc_sysroot(arch, version, dest, fetch)
                    self.assertEqual((dest / "lib64/loader").readlink(), Path("../usr/lib/loader"))
                    self.assertEqual((dest / "lib").readlink(), Path("usr/lib"))
                    self.assertEqual(fetch.call_count, 7)
                    self.assertTrue(any("libc6_" + version in call.args[0] for call in fetch.call_args_list))
                    for call in fetch.call_args_list:
                        self.assertTrue(call.args[0].endswith("_" + runtime.ARCHES[arch][1] + ".deb"))
                        self.assertRegex(call.args[1], r"^[0-9a-f]{64}$")

    def test_musl_sysroot_matches_manifest(self):
        recipe = runtime.musl_manifest()
        pins = recipe.pop("archives")
        self.assertEqual(set(pins), set(runtime.ARCHES))
        for arch, pin in pins.items():
            basename = f"musl-sysroot-{recipe['musl_version']}-{arch}-r{recipe['revision']}.tar.zst"
            self.assertTrue(pin["url"].endswith("/" + basename))
            self.assertRegex(pin["sha256"], r"^[0-9a-f]{64}$")
            fetch = mock.Mock(return_value=self.root / basename)
            dest = self.root / arch

            def extract(args, check):
                self.assertEqual(args, ["tar", "--zstd", "-xf", self.root / basename, "-C", dest])
                self.assertTrue(check)
                (dest / "usr/share").mkdir(parents=True)
                (dest / "usr/share/musl.json").write_text(json.dumps(recipe))

            with mock.patch.object(subprocess, "run", side_effect=extract):
                self.assertEqual(runtime.musl_sysroot(arch, dest, fetch), dest)
                fetch.assert_called_once_with(pin["url"], pin["sha256"])
                dest = self.root / (arch + "-stale")
                with mock.patch.object(runtime, "musl_manifest", return_value=dict(
                        recipe, revision=recipe["revision"] + 1, archives=pins)):
                    with self.assertRaisesRegex(ValueError, "patch manifest"):
                        runtime.musl_sysroot(arch, dest, fetch)

    def test_runtime_is_target_specific(self):
        for profile in runtime.SANITIZERS:
            files = runtime.runtime_files("22.1.8", "aarch64-unknown-linux-gnu", profile)
            self.assertIn("lib/clang/22/lib/aarch64-unknown-linux-gnu/libclang_rt.profile.a", files)
            for name in ("asan", "fuzzer", "fuzzer_no_main"):
                self.assertEqual(profile == "asan", any(n.endswith(f"libclang_rt.{name}.a") for n in files))
            self.assertEqual(profile in ("asan", "ubsan"),
                             any(n.endswith("libclang_rt.ubsan_standalone_cxx.a") for n in files))
            self.assertEqual(profile == "ubsan", any(n.endswith("libclang_rt.ubsan_standalone.a") for n in files))

    @unittest.skipUnless(shutil.which("zstd"), "needs zstd")
    def test_darwin_uses_sdk_libcxx(self):
        src = self.root / ("llvm-project-" + VERSION + ".src.tar.xz")
        with tarfile.open(src, "w:xz") as tar:
            tar.addfile(tarfile.TarInfo(f"llvm-project-{VERSION}.src/compiler-rt/include/sanitizer/asan_interface.h"))
            for name in ("llvm", "compiler-rt"):
                tar.addfile(tarfile.TarInfo(f"llvm-project-{VERSION}.src/{name}/LICENSE.TXT"))
        prefix = f"LLVM-{VERSION}-macOS-ARM64"
        binary = self.root / (prefix + ".tar.zst")
        files = runtime.runtime_files(VERSION, runtime.DARWIN, "base")
        for name in [*files, "bin/clang", "include/c++/v1/string", "lib/libc++.dylib"]:
            path = self.root / "binary" / prefix / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(name)
        runtime.pack(self.root / "binary", binary)
        with mock.patch.object(runtime, "load_jsonc", return_value={binary.name: runtime.sha256(binary)}):
            self.run_updater("--triple", runtime.DARWIN, "--source-sha256", runtime.sha256(src))
        [catalog] = self.output.glob("*.json")
        pin = json.loads(catalog.read_text())["target_runtimes"]["darwin-aarch64"]
        self.assertNotIn("libcxx_abi", pin)
        raw = subprocess.check_output(["zstd", "-dc", catalog.with_suffix(".tar.zst")])
        with tarfile.open(fileobj=io.BytesIO(raw)) as tar:
            self.assertCountEqual(tar.getnames(), [*files, "licenses/llvm.txt", "licenses/compiler-rt.txt",
                                                  "include/sanitizer/asan_interface.h", "runtime.json"])

    @unittest.skipUnless(shutil.which("zstd"), "needs zstd")
    def test_repack_is_pinned_reproducible_and_minimal(self):
        src = self.root / ("llvm-project-" + VERSION + ".src.tar.xz")
        with tarfile.open(src, "w:xz") as tar:
            header = tarfile.TarInfo(f"llvm-project-{VERSION}.src/compiler-rt/include/sanitizer/common_interface_defs.h")
            header.size = 3
            tar.addfile(header, io.BytesIO(b"abc"))
            for name in runtime.LICENSES:
                info = tarfile.TarInfo(f"llvm-project-{VERSION}.src/{name}/LICENSE.TXT")
                info.size = 3
                tar.addfile(info, io.BytesIO(b"abc"))
        prefix = f"LLVM-{VERSION}-Linux-X64"
        binary = self.root / (prefix + ".tar.zst")
        for name in [
            *runtime.runtime_files(VERSION, TRIPLE, "asan"), "bin/clang", "include/c++/v1/string",
            "share/libc++/v1/std/vector.inc", "share/libc++/v1/std.compat/cstdio.inc", "share/libc++/v1/std.pcm",
        ]:
            path = self.root / "binary" / prefix / name
            path.parent.mkdir(parents=True, exist_ok=True)
            if path.name == "__config_site":
                path.write_text("#define _LIBCPP_ABI_VERSION 1\n#define _LIBCPP_ABI_NAMESPACE __1\n")
            elif path.name == "__config":
                path.write_text("#  define _LIBCPP_VERSION 230108\n")
            else:
                path.write_text(name)
        runtime.pack(self.root / "binary", binary)
        with mock.patch.object(runtime, "load_jsonc", return_value={binary.name: runtime.sha256(binary)}):
            args = ["--source-sha256", runtime.sha256(src), "--compatible-compiler", "23.1.7"]
            self.run_updater(*args)
            self.run_updater(*args)
            with self.assertRaisesRegex(ValueError, "refusing to replace"):
                self.run_updater(*args, "--compatible-compiler", "23.1.6")
        [catalog] = self.output.glob("*.json")
        [archive] = self.output.glob("*.tar.zst")
        entry = json.loads(catalog.read_text())["target_runtimes"]["linux-x86_64"]
        self.assertEqual(runtime.sha256(archive), entry["sha256"])
        self.assertEqual(archive.resolve().as_uri(), entry["url"])
        self.assertEqual(["23.1.7", VERSION], entry["compatible_compilers"])
        raw = subprocess.check_output(["zstd", "-dc", archive])
        with tarfile.open(fileobj=io.BytesIO(raw)) as tar:
            self.assertIn("include/c++/v1/string", tar.getnames())
            self.assertIn("share/libc++/v1/std.cppm", tar.getnames())
            self.assertIn("share/libc++/v1/std.compat/cstdio.inc", tar.getnames())
            self.assertNotIn("share/libc++/v1/std.pcm", tar.getnames())
            self.assertNotIn("bin/clang", tar.getnames())
            self.assertFalse(any("asan" in name for name in tar.getnames()))
            self.assertIn("licenses/libcxx.txt", tar.getnames())
            self.assertTrue(all(member.mtime == 0 for member in tar))
            manifest = json.load(tar.extractfile("runtime.json"))
            self.assertEqual("repack", manifest["method"])
            self.assertIn(runtime.sha256(src), manifest["inputs"].values())
        self.assertNotIn("asan_ubsan", entry)
        with mock.patch.object(runtime, "load_jsonc", return_value={binary.name: runtime.sha256(binary)}):
            self.run_updater(*args, "--profile", "asan")
        [pin] = self.output.glob("*-asan-*.json")
        entry = json.loads(pin.read_text())["target_runtimes"]["linux-x86_64"]
        self.assertIs(entry["asan_ubsan"], True)
        raw = subprocess.check_output(["zstd", "-dc", pin.with_suffix(".tar.zst")])
        with tarfile.open(fileobj=io.BytesIO(raw)) as tar:
            self.assertIs(json.load(tar.extractfile("runtime.json"))["asan_ubsan"], True)
            self.assertIn(f"lib/clang/23/lib/{TRIPLE}/libclang_rt.ubsan_standalone_cxx.a", tar.getnames())


if __name__ == "__main__":
    unittest.main()
