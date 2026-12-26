import copy
import unittest

from check_ci import sanitizer_condition, validate
from ci_suites import LINUX_GROUPS, MACOS_GROUPS


def workflow():
    return {"jobs": {
        "linux": {"runs-on": "ubuntu-latest", "strategy": {"fail-fast": False, "matrix": {"suite": list(LINUX_GROUPS)}},
                  "steps": [{"run": "sudo sysctl -w vm.mmap_rnd_bits=28", "if": sanitizer_condition()}]},
        "linux_arm64": {"runs-on": "ubuntu-26.04-arm", "steps": [{"run": "python3 tests/scripts/run_ci.py linux arm64"}]},
        "macos": {"runs-on": "macos-latest", "strategy": {"fail-fast": False, "matrix": {"suite": list(MACOS_GROUPS)}}},
        "required_checks_done": {"runs-on": "ubuntu-latest", "needs": ["linux", "linux_arm64", "macos"]},
    }}


class WorkflowTest(unittest.TestCase):
    def test_expected_groups_and_budget(self):
        self.assertEqual(validate(workflow()), (19, 3))

    def test_native_arm64_checks_host_and_scenario(self):
        for change in ({"runs-on": "ubuntu-latest"}, {"runs-on": "ubuntu-26.04"}, {"steps": []}):
            doc = workflow()
            doc["jobs"]["linux_arm64"].update(change)
            with self.assertRaisesRegex(ValueError, "native Linux ARM64"):
                validate(doc)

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

    def test_address_space_tuning_cannot_become_unconditional(self):
        for condition in (None, "always()", "matrix.suite != 'quick'"):
            doc = workflow()
            doc["jobs"]["linux"]["steps"][0]["if"] = condition
            with self.assertRaisesRegex(ValueError, "address-space tuning"):
                validate(doc)
