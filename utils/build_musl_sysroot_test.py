"""Exercise the musl manifest without fetching sources or compiling libc."""

import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import build_musl_sysroot as musl


class MuslTest(unittest.TestCase):
    def setUp(self):
        self.recipe = json.loads(musl.MUSL_MANIFEST.read_bytes())

    def test_manifest(self):
        musl.validate(self.recipe)
        for key, bad in (("revision", 0), ("revision", True), ("musl_version", "1.2.3")):
            with self.subTest(key=key), self.assertRaises(ValueError):
                musl.validate(dict(self.recipe, **{key: bad}))

    def test_add_patch(self):
        patch = dict(advisory="local-1", description="Local backport",
                     url="https://example.org/backport", sha256="a" * 64)
        self.recipe["patches"].append(patch)
        musl.validate(self.recipe)
        for key, bad in (("sha256", ""), ("url", "http://example.org/1"), ("description", "")):
            with self.subTest(key=key), self.assertRaises(ValueError):
                musl.validate(dict(self.recipe, patches=[dict(patch, **{key: bad})]))
        with self.assertRaisesRegex(ValueError, "duplicate"):
            musl.validate(dict(self.recipe, patches=[patch, patch]))

    def test_attachments_with_same_basename(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp)
            for data in (b"first", b"second"):
                digest = hashlib.sha256(data).hexdigest()
                entry = {"url": "https://example.org/" + data.decode() + "/1", "sha256": digest}
                path = cache / digest / "1"
                path.parent.mkdir()
                path.write_bytes(data)
                with mock.patch("urllib.request.urlopen", side_effect=AssertionError):
                    self.assertEqual(musl.fetch(entry, cache).read_bytes(), data)
                    path.write_bytes(b"corrupt")
                    with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                        musl.fetch(entry, cache)


if __name__ == "__main__":
    unittest.main()
