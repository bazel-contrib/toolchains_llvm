"""Compiler sharing must not discard the original runtime-library inputs."""

import ast
from pathlib import Path
import unittest


class SharedRootsTest(unittest.TestCase):
    def test_shared_archive_roots_keep_compiler_and_linker_runtime_inputs(self):
        module = Path(__file__).resolve().parents[1] / "MODULE.bazel"
        calls = [n for n in ast.walk(ast.parse(module.read_text())) if isinstance(n, ast.Call)]
        toolchains, roots = {}, []
        for call in calls:
            if not isinstance(call.func, ast.Attribute) or not isinstance(call.func.value, ast.Name):
                continue
            if call.func.value.id != "llvm":
                continue
            kwargs = {arg.arg: arg.value for arg in call.keywords}
            if call.func.attr == "toolchain":
                toolchains[ast.literal_eval(kwargs["name"])] = kwargs
            elif call.func.attr == "toolchain_root" and "label" in kwargs:
                label = ast.literal_eval(kwargs["label"])
                if label.startswith("@llvm_toolchain_llvm//:"):
                    roots.append(ast.literal_eval(kwargs["name"]))
        self.assertTrue(roots)
        for name in roots:
            attrs = toolchains[name]
            if "absolute_paths" in attrs and ast.literal_eval(attrs["absolute_paths"]):
                continue  # Absolute installations are explicitly local dependencies.
            for key in ("extra_compiler_files", "extra_linker_files"):
                with self.subTest(toolchain=name, attribute=key):
                    self.assertIn(key, attrs)
                    self.assertEqual(ast.literal_eval(attrs[key]), "@llvm_toolchain_llvm//:runtime_shared_libraries")
