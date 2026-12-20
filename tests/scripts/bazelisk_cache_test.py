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
    def source(self, directory, mode):
        env = dict(os.environ, TMPDIR=directory, DOWNLOAD_MODE=mode)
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
