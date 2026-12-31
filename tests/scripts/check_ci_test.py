import copy
import unittest

from check_ci import sanitizer_condition, validate, validate_commit_gate, validate_runtime
from ci_suites import LINUX_GROUPS, MACOS_GROUPS


def workflow():
    jobs = {
        "linux": {"runs-on": "ubuntu-latest", "strategy": {"fail-fast": False, "matrix": {"suite": list(LINUX_GROUPS)}},
                  "steps": [{"run": "sudo sysctl -w vm.mmap_rnd_bits=28", "if": sanitizer_condition()}]},
        "linux_arm64": {"runs-on": "ubuntu-26.04-arm", "steps": [{"run": "python3 tests/scripts/run_ci.py linux arm64"}]},
        "macos": {"runs-on": "macos-26", "strategy": {"fail-fast": False, "matrix": {"suite": list(MACOS_GROUPS)}}},
    }
    for job in jobs.values():
        job["needs"] = "verified_commits"
    jobs["verified_commits"] = {"uses": "./.github/workflows/verified-commits.yml"}
    jobs["required_checks_done"] = {"runs-on": "ubuntu-latest", "needs": list(jobs)}
    return {"jobs": jobs}


class WorkflowTest(unittest.TestCase):
    def test_expected_groups_and_budget(self):
        self.assertEqual(validate(workflow()), (20, 3))

    def test_no_work_before_verification(self):
        for change in ({"needs": []}, {"if": "always()"}, {"if": "!cancelled()"}, {"if": "failure()"}):
            doc = workflow()
            doc["jobs"]["linux"].update(change)
            with self.assertRaisesRegex(ValueError, "linux must wait"):
                validate(doc)
        doc = workflow()
        doc["jobs"]["verified_commits"]["needs"] = "linux"
        with self.assertRaisesRegex(ValueError, "must run first"):
            validate(doc)

    def test_musl_sysroot_builds_are_gated(self):
        jobs = {"verified_commits": workflow()["jobs"]["verified_commits"], "build": {"needs": "verified_commits"}}
        validate_commit_gate(jobs)
        del jobs["build"]["needs"]
        with self.assertRaisesRegex(ValueError, "build must wait"):
            validate_commit_gate(jobs)

    def test_runtime_builds_are_gated(self):
        def build(target):
            return {"needs": "verified_commits",
                    "if": f"github.event_name == 'workflow_dispatch' || needs.verified_commits.outputs.build_{target} == 'true'"}

        jobs = {"verified_commits": {**workflow()["jobs"]["verified_commits"], "with": {"runtime": True}},
                "build": build("linux"), "darwin": {**build("darwin"), "runs-on": "macos-26"},
                "publish": {"needs": ["build", "darwin"],
                            "if": "github.event_name == 'workflow_dispatch' && vars.PUBLISH_LLVM_RUNTIMES == 'true' && github.ref == 'refs/heads/master'"}}
        validate_runtime({"jobs": jobs})
        for name, key, value in (("darwin", "needs", []), ("build", "if", "true"),
                                 ("darwin", "runs-on", "macos-latest"), ("verified_commits", "with", {}),
                                 ("publish", "if", "success()"), ("publish", "needs", ["build"])):
            changed = copy.deepcopy(jobs)
            changed[name][key] = value
            with self.subTest(name=name, key=key), self.assertRaises(ValueError):
                validate_runtime({"jobs": changed})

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
        doc["jobs"]["extra"] = {"runs-on": "macos-latest", "needs": "verified_commits"}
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
