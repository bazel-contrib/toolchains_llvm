"""The compatibility policy must follow SDK contents, not host OS/version."""

from pathlib import Path
import subprocess
import tempfile
import unittest


class NativeSDKTest(unittest.TestCase):
    def test_sdk_architecture_detection(self):
        helper = Path(__file__).with_name("native_sdk_linker.sh")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "usr/lib").mkdir(parents=True)
            stub = root / "usr/lib/libSystem.tbd"
            for content, expected in ((None, 1), ("targets: [ arm64-macos ]\n", 1),
                                      ("targets: [ arm64-macos, arm64e.x1-macos ]\n", 0)):
                if content is not None:
                    stub.write_text(content)
                result = subprocess.run(["bash", "-c", 'source "$1"; native_sdk_requires_linker_override "$2"', "bash", str(helper), str(root)])
                self.assertEqual(result.returncode, expected)
