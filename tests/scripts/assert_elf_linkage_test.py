"""Do not count the wrong linkage mode as a passing cross-execution case."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class ElfLinkageTest(unittest.TestCase):
    def check(self, expected, interpreter, needed, readelf_fails=False):
        helper = Path(__file__).with_name("assert_elf_linkage.sh")
        with tempfile.TemporaryDirectory() as directory:
            readelf = Path(directory) / "readelf"
            readelf.write_text('''#!/bin/bash
if [[ ${READELF_FAIL} == 1 ]]; then exit 2; fi
case "$1" in
-l) printf '%s\\n' "$PROGRAM_HEADERS" ;;
-d) printf '%s\\n' "$DYNAMIC_SECTION" ;;
esac
''')
            readelf.chmod(0o755)
            env = dict(os.environ, PATH=directory + os.pathsep + os.environ["PATH"],
                       PROGRAM_HEADERS="  INTERP 0x40" if interpreter else "  LOAD 0x0",
                       DYNAMIC_SECTION="  (NEEDED) Shared library: [libc.so.6]" if needed else "No dynamic section",
                       READELF_FAIL="1" if readelf_fails else "0")
            return subprocess.run(["bash", str(helper), "probe.elf", expected], env=env,
                                  text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def test_expected_dynamic_and_static_modes_pass(self):
        self.assertEqual(self.check("dynamic", True, True).returncode, 0)
        self.assertEqual(self.check("static", False, False).returncode, 0)

    def test_static_rejects_interpreter_or_needed_libraries(self):
        for interpreter, needed in ((True, False), (False, True), (True, True)):
            with self.subTest(interpreter=interpreter, needed=needed):
                result = self.check("static", interpreter, needed)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Expected static ELF linkage", result.stderr)

    def test_dynamic_requires_both_loader_and_dependencies(self):
        for interpreter, needed in ((True, False), (False, True), (False, False)):
            with self.subTest(interpreter=interpreter, needed=needed):
                self.assertNotEqual(self.check("dynamic", interpreter, needed).returncode, 0)

    def test_unknown_modes_and_readelf_errors_fail(self):
        self.assertNotEqual(self.check("typo", False, False).returncode, 0)
        self.assertNotEqual(self.check("static", False, False, readelf_fails=True).returncode, 0)
