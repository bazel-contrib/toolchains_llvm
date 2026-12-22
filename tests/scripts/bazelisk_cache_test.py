"""A failed Bazelisk download must not poison the reusable executable cache."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


HELPER = Path(__file__).with_name("bazel.sh")
SOURCE = r'''
# Deliberately no errexit: the version resolver sources the helper this way.
uname() { if [[ ${1:-} == -m ]]; then echo x86_64; else echo Linux; fi; }
sha256sum() {
  if [[ $(<"$1") == verified-bazelisk ]]; then
    printf '%s  %s\n' "${bazelisk_sha}" "$1"
  else
    printf 'wrong-checksum  %s\n' "$1"
  fi
}
curl() {
  while [[ $# -gt 0 ]]; do
    if [[ $1 == -o ]]; then shift; break; fi
    shift
  done
  printf '%s\n' "$1" >>"${TMPDIR}/downloads"
  case "${DOWNLOAD_MODE}" in
  partial) printf partial >"$1"; return 22 ;;
  corrupt) printf corrupt >"$1" ;;
  good) printf verified-bazelisk >"$1" ;;
  esac
}
source "$1"
exit $?
'''


class BazeliskCacheTest(unittest.TestCase):
    def source(self, directory, mode, *, reuse=True, cache_directory=None):
        env = dict(os.environ, TMPDIR=directory, DOWNLOAD_MODE=mode)
        env.pop("TEST_BAZELISK_DIR", None)
        if reuse:
            env["TEST_BAZELISK_DIR"] = str(cache_directory or directory)
        return subprocess.run(["bash", "-c", SOURCE, "bash", str(HELPER)], env=env,
                              text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=10)

    def test_failed_download_is_not_published_and_next_invocation_recovers(self):
        for mode in ("partial", "corrupt"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as directory:
                cache = Path(directory) / "bazelisk-v1.28.0-linux-amd64"
                self.assertNotEqual(self.source(directory, mode).returncode, 0)
                self.assertFalse(cache.exists())
                self.assertEqual(list(Path(directory).glob("*.download.*")), [])
                self.assertEqual(self.source(directory, "good").returncode, 0)
                self.assertEqual(cache.read_text(), "verified-bazelisk")
                self.assertTrue(os.access(cache, os.X_OK))
                downloads = (Path(directory) / "downloads").read_text().splitlines()
                self.assertEqual(len(downloads), 2)
                self.assertEqual(len(set(downloads)), 2)

    def test_invalid_executable_cache_hit_is_replaced(self):
        with tempfile.TemporaryDirectory() as directory:
            cache = Path(directory) / "bazelisk-v1.28.0-linux-amd64"
            cache.write_text("invalid cached binary")
            cache.chmod(0o755)
            self.assertEqual(self.source(directory, "good").returncode, 0)
            self.assertEqual(cache.read_text(), "verified-bazelisk")
            self.assertEqual(len((Path(directory) / "downloads").read_text().splitlines()), 1)

    def test_verified_cache_hit_does_not_download(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertEqual(self.source(directory, "good").returncode, 0)
            self.assertEqual(self.source(directory, "partial").returncode, 0)
            self.assertEqual(len((Path(directory) / "downloads").read_text().splitlines()), 1)

    def test_standalone_shared_tmpdir_never_reuses_an_executable(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertEqual(self.source(directory, "good", reuse=False).returncode, 0)
            self.assertNotEqual(self.source(directory, "partial", reuse=False).returncode, 0)
            self.assertEqual(len((Path(directory) / "downloads").read_text().splitlines()), 2)

    def test_shared_or_symlinked_cache_directory_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            shared = Path(directory) / "shared"
            shared.mkdir()
            shared.chmod(0o777)
            symlink = Path(directory) / "link"
            symlink.symlink_to(shared, target_is_directory=True)
            for path in (shared, symlink):
                with self.subTest(path=path):
                    self.assertNotEqual(self.source(directory, "good", cache_directory=path).returncode, 0)
                    self.assertFalse((Path(directory) / "downloads").exists())

    def test_symlinked_executable_is_rejected_without_touching_target(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "foreign"
            target.write_text("verified-bazelisk")
            target.chmod(0o700)
            (Path(directory) / "bazelisk-v1.28.0-linux-amd64").symlink_to(target)
            self.assertNotEqual(self.source(directory, "good").returncode, 0)
            self.assertEqual(target.read_text(), "verified-bazelisk")
            self.assertFalse((Path(directory) / "downloads").exists())

    def test_cached_executable_permissions_are_private_before_reuse(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertEqual(self.source(directory, "good").returncode, 0)
            cache = Path(directory) / "bazelisk-v1.28.0-linux-amd64"
            cache.chmod(0o777)
            self.assertEqual(self.source(directory, "partial").returncode, 0)
            self.assertEqual(cache.stat().st_mode & 0o777, 0o700)
