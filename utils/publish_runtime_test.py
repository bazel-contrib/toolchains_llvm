"""Exercise interrupted workflow publication against a local release directory."""

import hashlib
import json
import os
from pathlib import Path
import shutil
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
import hashlib, json, os, sys
from pathlib import Path

dest = Path(os.environ["DEST"])
args = sys.argv[1:]
starter = os.environ.get("STARTER", "")

def record(path):
    return dict(name=path.name, id=path.stat().st_ino, size=path.stat().st_size,
                digest="sha256:" + hashlib.sha256(path.read_bytes()).hexdigest(),
                state="starter" if path.name == starter and not (dest.parent / "cleared").exists() else "uploaded")

if args[1] == "repos/repo/releases/tags/test":
    release_id = 456 if (dest.parent / "moved").exists() else 123
    if "--jq" in args:
        print(release_id)
    else:
        print(json.dumps(dict(id=release_id, assets=[record(p) for p in dest.iterdir()],
                              upload_url="https://uploads.github.com/repos/repo/releases/123/assets{?name,label}")))
elif args[-1] == "repos/repo/releases/123/assets?per_page=100":
    print(json.dumps([[], [record(p) for p in dest.iterdir()]]))
else:
    path = next(p for p in dest.iterdir() if args[-1] == "repos/repo/releases/assets/" + str(p.stat().st_ino))
    if args[1:3] == ["--method", "DELETE"]:
        assert path.name == starter and path.stat().st_size == 0
        path.unlink()
        (dest.parent / "cleared").touch()
    else:
        item = record(path)
        if os.environ.get("COMPLETED"):
            item["state"] = "uploaded"
        print(json.dumps(item))
""")
        gh.chmod(0o755)
        curl = self.root / "curl"
        curl.write_text("""#!/usr/bin/env python3
import os, shutil, sys
from pathlib import Path

dest = Path(os.environ["DEST"])
args = sys.argv[1:]
if "--data-binary" not in args:
    assert any(arg.startswith(dest.as_uri() + "/") for arg in args)
    # In the final comparison, the first archive was already verified.
    if (dest / "b.json").exists() and (dest / "b.tar.zst").as_uri() in args:
        if os.environ["CHANGE"] == "late_delete":
            (dest / "a.tar.zst").unlink()
        if os.environ["CHANGE"] == "late_replace":
            (dest / "a.tar.zst").write_bytes(b"unrelated")
    os.execv(os.environ["LOCAL_CURL"], ["curl", *args])
index = args.index("--data-binary")
path = Path(args[index + 1].removeprefix("@"))
assert args[index + 2] == "https://uploads.github.com/repos/repo/releases/123/assets?name=" + path.name
assert sys.stdin.read().strip() == "Authorization: Bearer fake"
if (dest / path.name).exists() or os.environ["STOP_AT"] == path.name:
    sys.exit(3)
shutil.copy(path, dest)
if path.name == "b.json":
    if os.environ["CHANGE"] == "move":
        (dest.parent / "moved").touch()
    if os.environ["CHANGE"] == "delete":
        (dest / "a.tar.zst").unlink()
    if os.environ["CHANGE"] == "replace":
        (dest / "a.tar.zst").write_bytes(b"unrelated")
""")
        curl.chmod(0o755)
        for name, arch in (("a", "x86_64"), ("b", "x86_64"), ("c", "aarch64")):
            folder = self.root / name
            folder.mkdir()
            archive = folder / (name + ".tar.zst")
            archive.write_bytes(name.encode())
            pin = {"triple": arch + "-unknown-linux-gnu", "url": (self.release / archive.name).as_uri(),
                   "sha256": hashlib.sha256(archive.read_bytes()).hexdigest()}
            if name == "c":
                pin["glibc_version"] = "2.28"
            (folder / (name + ".json")).write_text(json.dumps(
                {"schema_version": 2 if name == "c" else 1, "target_runtimes": {"linux-" + arch: pin}}))

    def publish(self, stop_at="", starter="", completed="", change="", dirs=("a", "b")):
        env = dict(os.environ, PATH=f"{self.root}{os.pathsep}{os.environ['PATH']}",
                   GH_TOKEN="fake", LOCAL_CURL=shutil.which("curl"), CHANGE=change,
                   GH_REPO="repo", RELEASE="test", GITHUB_SERVER_URL=self.root.as_uri(),
                   DEST=str(self.release), STOP_AT=stop_at, STARTER=starter, COMPLETED=completed)
        return subprocess.run(["bash", Path(__file__).resolve().with_name("publish_runtime.sh"), *dirs],
                              cwd=self.root, env=env, check=False, timeout=30).returncode

    def test_reject_legacy_schema_for_glibc_pin(self):
        path = self.root / "c/c.json"
        data = json.loads(path.read_text())
        data["schema_version"] = 1
        path.write_text(json.dumps(data))
        self.assertNotEqual(self.publish(dirs=("a", "c")), 0)
        self.assertFalse(list(self.release.iterdir()))

    def test_native_matrix(self):
        self.assertNotEqual(self.publish(dirs=("a", "b", "c", "a")), 0)
        self.assertFalse(list(self.release.iterdir()))
        self.assertEqual(self.publish(dirs=("a", "b", "c")), 0)
        self.assertEqual(len(list(self.release.iterdir())), 6)

    def test_darwin_with_linux(self):
        path = self.root / "b/b.json"
        data = json.loads(path.read_text())
        pin = data["target_runtimes"].pop("linux-x86_64")
        data["target_runtimes"]["darwin-aarch64"] = dict(pin, triple="aarch64-apple-darwin", profile="base")
        path.write_text(json.dumps(data))
        self.assertEqual(self.publish(), 0)
        self.assertEqual(len(list(self.release.iterdir())), 4)

    def test_invalid_platform(self):
        path = self.root / "c/c.json"
        path.write_text(path.read_text().replace("linux-aarch64", "linux-x86_64"))
        self.assertNotEqual(self.publish(dirs=("a", "b", "c")), 0)
        self.assertFalse(list(self.release.iterdir()))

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

    def test_release_changed_during_last_upload(self):
        self.assertNotEqual(self.publish(change="move"), 0)

    def test_recheck_preexisting_archive_on_retry(self):
        for change in ("delete", "replace", "late_delete", "late_replace"):
            with self.subTest(change=change):
                for path in self.release.iterdir():
                    path.unlink()
                self.assertNotEqual(self.publish("b.json"), 0)
                self.assertNotEqual(self.publish(change=change), 0)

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
