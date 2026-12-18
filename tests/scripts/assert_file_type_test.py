"""File diagnostics must preserve earlier output in regular CI log files."""

from pathlib import Path
import subprocess
import tempfile
import unittest


class FileTypeTest(unittest.TestCase):
    def check_log(self, pattern, expected):
        helper = Path(__file__).with_name("assert_file_type.sh")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            payload = root / "an input"
            payload.write_text("example payload\n")
            log = root / "scenario.log"
            log.write_text("earlier Bazel output\n")
            with log.open("a") as stream:
                result = subprocess.run(["bash", str(helper), str(payload), pattern],
                                        stdout=stream, stderr=subprocess.STDOUT)
            self.assertEqual(result.returncode, expected)
            text = log.read_text()
            self.assertTrue(text.startswith("earlier Bazel output\n"), text)
            self.assertIn("an input", text)
            self.assertIn("ASCII text", text)

    def test_success_preserves_previous_log(self):
        self.check_log("ASCII text", 0)

    def test_mismatch_still_prints_type_and_preserves_previous_log(self):
        self.check_log("Mach-O", 1)
