"""Check cleanup ownership on failure without running Bazel."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class ReproducibilityTest(unittest.TestCase):
    def test_cleanup_on_build_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "hermetic_llvm").mkdir()
            scripts = root / "scripts"
            scripts.mkdir()
            script = scripts / "run_reproducibility_tests.sh"
            script.write_text(Path(__file__).with_name(script.name).read_text())
            (scripts / "bazel.sh").write_text("bazel=false\ncommon_test_args=(--batch)\n")
            env = dict(os.environ, TMPDIR=directory)
            env.pop("TEST_BAZEL_OUTPUT_ROOT", None)
            self.assertEqual(subprocess.run(["bash", str(script)], env=env).returncode, 1)
            self.assertFalse(list(root.glob("llvm-repro.*")))

            # Only the driver knows when its process group has drained.
            env["TEST_BAZEL_OUTPUT_ROOT"] = directory
            self.assertEqual(subprocess.run(["bash", str(script)], env=env).returncode, 1)
            self.assertEqual(len(list(root.glob("llvm-repro.*"))), 1)
