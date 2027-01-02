import ast
import copy
from pathlib import Path
import re
import unittest

from check_darwin_runtime import validate


def actions():
    return {
        "artifacts": [{"id": 1, "execPath": "bazel-out/bin/source-kido"}],
        "depSetOfFiles": [
            {"id": 1, "directArtifactIds": [1]},
            {"id": 2, "transitiveDepSetIds": [1]},
        ],
        "actions": [{"mnemonic": "DarwinGenerate", "inputDepSetIds": [2]}],
    }


class DarwinRuntimeTest(unittest.TestCase):
    def test_source_cli_is_a_transitive_input(self):
        self.assertEqual(validate(actions(), ["bazel-out/bin/source-kido"]), 1)

    def test_fragment_paths_and_string_ids(self):
        document = actions()
        document["artifacts"] = [{"id": "1", "pathFragmentId": "3"}]
        document["pathFragments"] = [
            {"id": 1, "label": "bazel-out"},
            {"id": 2, "parentId": 1, "label": "bin"},
            {"id": 3, "parentId": 2, "label": "source-kido"},
        ]
        self.assertEqual(validate(document, ["bazel-out/bin/source-kido"]), 1)

    def test_empty_source_selection_is_rejected(self):
        with self.assertRaisesRegex(ValueError, "No source-built"):
            validate(actions(), [])

    def test_unrelated_artifact_does_not_count_as_an_input(self):
        document = actions()
        document["artifacts"].append({"id": 2, "execPath": "old-prebuilt/kido"})
        document["depSetOfFiles"][0]["directArtifactIds"] = [2]
        with self.assertRaisesRegex(ValueError, "does not declare"):
            validate(document, ["bazel-out/bin/source-kido"])

    def test_every_generator_must_use_the_source_cli(self):
        document = actions()
        document["actions"].append({"mnemonic": "DarwinGenerate"})
        with self.assertRaisesRegex(ValueError, "does not declare"):
            validate(document, ["bazel-out/bin/source-kido"])

    def test_missing_generator_is_rejected(self):
        document = copy.deepcopy(actions())
        document["actions"] = []
        with self.assertRaisesRegex(ValueError, "No Darwin generator"):
            validate(document, ["bazel-out/bin/source-kido"])


class DarwinExampleTest(unittest.TestCase):
    root = Path(__file__).resolve().parents[2]

    def test_example_patch_is_a_main_repository_file(self):
        fixture = self.root / "tests/darwin_linux"
        tree = ast.parse((fixture / "MODULE.bazel").read_text())
        overrides = [node for node in ast.walk(tree) if isinstance(node, ast.Call)
                     and isinstance(node.func, ast.Name) and node.func.id == "archive_override"]
        settings = [{kw.arg: ast.literal_eval(kw.value) for kw in node.keywords
                     if kw.arg in ("module_name", "patch_strip", "patches")} for node in overrides]
        kido = next(setting for setting in settings if setting["module_name"] == "rules_kido")
        self.assertEqual(kido["patch_strip"], 1)
        self.assertTrue(kido["patches"])
        for label in kido["patches"]:
            self.assertTrue(label.startswith("//"))
            package, name = label[2:].split(":")
            self.assertTrue((fixture / package / name).is_file())

    def test_documented_override_uses_local_patch_labels(self):
        guide = (self.root / "docs/darwin-linux.md").read_text()
        snippets = re.findall(r"patches\s*=\s*(\[[^\]\n]*\])", guide)
        self.assertTrue(snippets, "Document the patch attribute for consumers")
        for snippet in snippets:
            for label in ast.literal_eval(snippet):
                self.assertTrue(label.startswith("//"), "archive_override patches must be in the consumer's main repository")

    def test_kido_patch_only_exposes_cli_selection(self):
        patch = (self.root / "tests/darwin_linux/patches/rules_kido_cli_override.patch").read_text()
        changed = re.findall(r"^\+\+\+ b/(.+)$", patch, re.MULTILINE)
        self.assertCountEqual(changed, ["kido/private/toolchains.bzl", "kido/BUILD.bazel"])
        source = (self.root / "tests/darwin_linux/source_tools.bzl").read_text()
        self.assertIn('load("@rules_kido//kido/private:toolchains.bzl", "declare_toolchains")', source)
        for test_infrastructure in ("MODULE.bazel", "rules_go", "gazelle", "go_sdk", "go_cross_binary", "test_suite"):
            self.assertNotIn(test_infrastructure, patch)

    def test_source_build_dependencies_belong_to_the_consumer(self):
        fixture = self.root / "tests/darwin_linux"
        tree = ast.parse((fixture / "MODULE.bazel").read_text())
        deps = [{kw.arg: ast.literal_eval(kw.value) for kw in node.keywords}
                for node in ast.walk(tree) if isinstance(node, ast.Call)
                and isinstance(node.func, ast.Name) and node.func.id == "bazel_dep"]
        names = {dep["name"] for dep in deps if not dep.get("dev_dependency", False)}
        self.assertTrue({"rules_go", "gazelle", "platforms"}.issubset(names))
        self.assertTrue({"bazel_lib", "tar.bzl"}.isdisjoint(names))
        self.assertIn("go_cross_binary(", (fixture / "source_tools.bzl").read_text())

    def test_example_does_not_require_extension_isolation(self):
        fixture = self.root / "tests/darwin_linux/MODULE.bazel"
        self.assertNotRegex(fixture.read_text(), r"isolate\s*=\s*True")
        self.assertNotIn("--experimental_isolated_extension_usages", (self.root / "tests/scripts/run_darwin_linux_tests.sh").read_text())

    def test_source_runtime_aligns_clock_after_upstream_patches(self):
        fixture = self.root / "tests/darwin_linux"
        tree = ast.parse((fixture / "MODULE.bazel").read_text())
        overrides = [node for node in ast.walk(tree) if isinstance(node, ast.Call)
                     and isinstance(node.func, ast.Attribute) and node.func.attr == "module_override"
                     and isinstance(node.func.value, ast.Name) and node.func.value.id == "go_deps"]
        self.assertEqual(len(overrides), 1)
        patches = next(ast.literal_eval(kw.value) for kw in overrides[0].keywords if kw.arg == "patches")
        self.assertEqual(patches, [
            "@rules_kido//runner:kido-tcg-clock.patch",
            "@rules_kido//runner:kido-copy-back.patch",
            "@rules_kido//runner:kido-reported-capacity.patch",
            "@rules_kido//runner:kido-disk-scan.patch",
            "@rules_kido//release:kido-build.patch",
            "@kido_version//:kido_source_version.patch",
            "//patches:kido_source_clock.patch",
        ])
        patch = (fixture / "patches/kido_source_clock.patch").read_text()
        self.assertEqual(re.findall(r"^\+\+\+ b/(.+)$", patch, re.MULTILINE), ["internal/runtime/kvm_topology.go"])
        additions = [line[1:].strip() for line in patch.splitlines() if line.startswith("+") and not line.startswith("+++")]
        self.assertEqual(additions, ['"-icount", "shift=3,sleep=on,align=on",'])

    def test_kido_tool_has_pinned_sources(self):
        fixture = self.root / "tests/darwin_linux"
        module = "github.com/kido-sh/kido"
        go_mod = (fixture / "go.mod").read_text()
        self.assertIn(f"tool {module}/cmd/kido", go_mod.splitlines())
        version = re.search(r"github\.com/kido-sh/kido v(\S+)", go_mod).group(1)
        checksums = (fixture / "go.sum").read_text()
        self.assertIn(f"{module} v{version} h1:", checksums)
        self.assertIn(f"{module} v{version}/go.mod h1:", checksums)

    def test_guest_regressions_do_not_invoke_upstream_unit_tests(self):
        build = (self.root / "tests/darwin_linux/BUILD.bazel").read_text()
        script = (self.root / "tests/scripts/run_darwin_linux_tests.sh").read_text()
        for text in (build, script):
            self.assertNotIn("tcg_clock_test", text)
            self.assertNotIn("runtime_test", text)
        self.assertIn("--runs_per_test=3 //:execution_test //:host_consumer_test", script)

    def test_patches_have_explicit_git_file_boundaries(self):
        patch = (self.root / "tests/darwin_linux/patches/rules_kido_cli_override.patch").read_text()
        files = re.findall(r"^\+\+\+ b/", patch, re.MULTILINE)
        headers = re.findall(r"^diff --git a/", patch, re.MULTILINE)
        self.assertTrue(files)
        self.assertEqual(len(headers), len(files), "Bazel 8 needs explicit multi-file patch boundaries")
