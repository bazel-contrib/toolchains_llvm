import copy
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
