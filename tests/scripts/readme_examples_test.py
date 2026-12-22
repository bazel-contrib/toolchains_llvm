"""Keep README configuration snippets usable after the Bzlmod-only migration."""

import ast
from pathlib import Path
import re
import unittest


class ReadmeExamplesTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        readme = (Path(__file__).resolve().parents[2] / "README.md").read_text()
        cls.examples = re.findall(r"^```starlark\n(.*?)^```", readme, re.MULTILINE | re.DOTALL)

    def test_starlark_examples_parse(self):
        self.assertTrue(self.examples)
        for number, example in enumerate(self.examples, 1):
            with self.subTest(example=number):
                ast.parse(example)

    def test_configuration_examples_use_module_extension(self):
        workspace_style = {
            "bazel_toolchain_dependencies",
            "llvm_feature_override",
            "llvm_register_toolchains",
            "llvm_toolchain",
        }
        for number, example in enumerate(self.examples, 1):
            with self.subTest(example=number):
                for node in ast.walk(ast.parse(example)):
                    if isinstance(node, ast.Call) and isinstance(node.func, ast.Name):
                        self.assertNotIn(node.func.id, workspace_style, "Use the MODULE.bazel extension instead")

    def test_examples_do_not_combine_version_attributes(self):
        for number, example in enumerate(self.examples, 1):
            with self.subTest(example=number):
                for node in ast.walk(ast.parse(example)):
                    if isinstance(node, ast.Call):
                        attributes = {arg.arg for arg in node.keywords}
                        self.assertLessEqual(len(attributes & {"llvm_version", "llvm_versions"}), 1)
