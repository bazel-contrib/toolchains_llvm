import copy
import unittest

from check_ci import validate
from ci_suites import LINUX_GROUPS, MACOS_GROUPS


def workflow():
    return {"jobs": {
        "linux": {"runs-on": "ubuntu-latest", "strategy": {"fail-fast": False, "matrix": {"suite": list(LINUX_GROUPS)}}},
        "macos": {"runs-on": "macos-latest", "strategy": {"fail-fast": False, "matrix": {"suite": list(MACOS_GROUPS)}}},
        "required_checks_done": {"runs-on": "ubuntu-latest", "needs": ["linux", "macos"]},
    }}


class WorkflowTest(unittest.TestCase):
    def test_expected_groups_and_budget(self):
        self.assertEqual(validate(workflow()), (18, 3))

    def test_missing_gate_dependency_fails(self):
        doc = workflow()
        doc["jobs"]["unwired"] = {"runs-on": "ubuntu-latest"}
        with self.assertRaisesRegex(ValueError, "missing=.*unwired"):
            validate(doc)

    def test_extra_native_job_exceeds_budget(self):
        doc = workflow()
        doc["jobs"]["extra"] = {"runs-on": "macos-latest"}
        doc["jobs"]["required_checks_done"]["needs"].append("extra")
        with self.assertRaisesRegex(ValueError, "budget exceeded"):
            validate(doc)

    def test_missing_scenario_and_fail_fast_are_rejected(self):
        for mutate in (lambda job: job["strategy"]["matrix"]["suite"].pop(),
                       lambda job: job["strategy"].update({"fail-fast": True})):
            doc = copy.deepcopy(workflow())
            mutate(doc["jobs"]["macos"])
            with self.assertRaises(ValueError):
                validate(doc)
