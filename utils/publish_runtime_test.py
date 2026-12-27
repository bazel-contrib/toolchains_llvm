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
        gh.write_text("""#!/usr/bin/env python3
import json, os, shutil, sys
from pathlib import Path

dest = Path(os.environ["DEST"])
args = sys.argv[1:]
starter = os.environ.get("STARTER", "")

def record(path):
    return dict(name=path.name, id=path.stat().st_ino, size=path.stat().st_size,
                state="starter" if path.name == starter else "uploaded")

if args[:2] == ["release", "upload"]:
    path = Path(args[3])
    if (dest / path.name).exists() or os.environ["STOP_AT"] == path.name:
        sys.exit(3)
    shutil.copy(path, dest)
elif args[1] == "repos/repo/releases/tags/test":
    print(123)
elif args[-1] == "repos/repo/releases/123/assets?per_page=100":
    print(json.dumps([[], [record(p) for p in dest.iterdir()]]))
else:
    path = next(p for p in dest.iterdir() if args[-1] == "repos/repo/releases/assets/" + str(p.stat().st_ino))
    if args[1:3] == ["--method", "DELETE"]:
        assert path.name == starter and path.stat().st_size == 0
        path.unlink()
    else:
        item = record(path)
        if os.environ.get("COMPLETED"):
            item["state"] = "uploaded"
        print(json.dumps(item))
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

    def publish(self, stop_at="", starter="", completed=""):
        env = dict(os.environ, PATH=f"{self.root}{os.pathsep}{os.environ['PATH']}",
                   GH_REPO="repo", RELEASE="test", GITHUB_SERVER_URL=self.root.as_uri(),
                   DEST=str(self.release), STOP_AT=stop_at, STARTER=starter, COMPLETED=completed)
        return subprocess.run(["bash", Path(__file__).resolve().with_name("publish_runtime.sh"), "a", "b"],
                              cwd=self.root, env=env, check=False, timeout=30).returncode

    def test_resume_and_replay(self):
        self.assertNotEqual(self.publish("a.json"), 0)
        self.assertEqual(sorted(p.name for p in self.release.iterdir()), ["a.tar.zst", "b.tar.zst"])
        self.assertEqual(self.publish(), 0)
        self.assertEqual(self.publish(), 0)
        self.assertEqual(len(list(self.release.iterdir())), 4)

    def test_empty_starter(self):
        asset = self.release / "a.tar.zst"
        asset.touch()
        self.assertEqual(self.publish(starter=asset.name), 0)
        self.assertEqual(asset.read_bytes(), b"a")
        self.assertEqual(len(list(self.release.iterdir())), 4)

    def test_preserve_changed_or_nonempty_starter(self):
        asset = self.release / "a.tar.zst"
        asset.touch()
        self.assertNotEqual(self.publish(starter=asset.name, completed="true"), 0)
        self.assertEqual(asset.read_bytes(), b"")
        asset.write_bytes(b"partial")
        self.assertNotEqual(self.publish(starter=asset.name), 0)
        self.assertEqual(asset.read_bytes(), b"partial")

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
