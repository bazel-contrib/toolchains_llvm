"""Exercise interrupted workflow publication against a local release directory."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class PublishRuntimeTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory(dir=os.environ.get("TEST_TMPDIR"))
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.release = self.root / "repo/releases/download/test"
        self.release.mkdir(parents=True)
        gh = self.root / "gh"
        gh.write_text("""#!/bin/bash
set -eu
case "$2" in
  view) ls -1 "$DEST" ;;
  upload)
    [[ ! -e $DEST/${4##*/} ]] || exit 3
    [[ ${STOP_AT:-} != "${4##*/}" ]] || exit 4
    cp "$4" "$DEST/"
    ;;
  *) exit 2 ;;
esac
""")
        gh.chmod(0o755)
        for name in ("a", "b"):
            folder = self.root / name
            folder.mkdir()
            archive = folder / (name + ".tar.zst")
            archive.write_bytes(name.encode())
            pin = {"url": (self.release / archive.name).as_uri(),
                   "sha256": hashlib.sha256(archive.read_bytes()).hexdigest()}
            (folder / (name + ".json")).write_text(json.dumps({"target_runtimes": {"linux-x86_64": pin}}))

    def publish(self, stop_at=""):
        env = dict(os.environ, PATH=f"{self.root}{os.pathsep}{os.environ['PATH']}",
                   GH_REPO="repo", RELEASE="test", GITHUB_SERVER_URL=self.root.as_uri(),
                   DEST=str(self.release), STOP_AT=stop_at)
        return subprocess.run(["bash", Path(__file__).resolve().with_name("publish_runtime.sh"), "a", "b"],
                              cwd=self.root, env=env, check=False, timeout=30).returncode

    def test_resume_and_replay(self):
        self.assertNotEqual(self.publish("a.json"), 0)
        self.assertEqual(sorted(p.name for p in self.release.iterdir()), ["a.tar.zst", "b.tar.zst"])
        self.assertEqual(self.publish(), 0)
        self.assertEqual(self.publish(), 0)
        self.assertEqual(len(list(self.release.iterdir())), 4)

    def test_conflicting_release(self):
        asset = self.release / "b.tar.zst"
        asset.write_bytes(b"old")
        self.assertNotEqual(self.publish(), 0)
        self.assertEqual(list(self.release.iterdir()), [asset])
        self.assertEqual(asset.read_bytes(), b"old")

    def test_corrupt_artifact(self):
        (self.root / "b/b.tar.zst").write_bytes(b"changed")
        self.assertNotEqual(self.publish(), 0)
        self.assertFalse(list(self.release.iterdir()))


if __name__ == "__main__":
    unittest.main()
