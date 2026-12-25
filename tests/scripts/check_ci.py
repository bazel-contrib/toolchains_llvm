"""Validate actual workflow JSON (parsed by yq), scenario wiring and runner budget."""

import itertools
import json
import sys

from ci_suites import LINUX_GROUPS, MACOS_GROUPS, SANITIZER_GROUPS


def sanitizer_condition():
    return "contains(fromJSON('{}'), matrix.suite)".format(json.dumps(SANITIZER_GROUPS, separators=(",", ":")))


def validate(workflow):
    jobs = workflow["jobs"]
    required = set(jobs) - {"required_checks_done"}
    wired = set(jobs["required_checks_done"]["needs"])
    if required != wired:
        raise ValueError("Required gate mismatch: missing={}, obsolete={}".format(sorted(required - wired), sorted(wired - required)))
    for name, expected in (("macos", MACOS_GROUPS), ("linux", LINUX_GROUPS)):
        job = jobs[name]
        suites = job["strategy"]["matrix"]["suite"]
        if set(suites) != set(expected) or len(suites) != len(expected):
            raise ValueError("Scenario groups missing or duplicated in " + name)
        if job["strategy"].get("fail-fast", True):
            raise ValueError("Independent scenario groups must not cancel each other: " + name)
    arm = jobs.get("linux_arm64", {})
    if arm.get("runs-on") != "ubuntu-24.04-arm" or not any(
        "tests/scripts/run_ci.py linux arm64" in step.get("run", "") for step in arm.get("steps", [])
    ):
        raise ValueError("Missing native Linux ARM64 scenario")
    tuning = [step for step in jobs["linux"].get("steps", []) if "vm.mmap_rnd_bits" in step.get("run", "")]
    if len(tuning) != 1 or tuning[0].get("if") != sanitizer_condition():
        raise ValueError("Sanitizer address-space tuning must be scoped to " + ", ".join(SANITIZER_GROUPS))
    allocations = macos = 0
    for name, job in jobs.items():
        matrix = job.get("strategy", {}).get("matrix", {})
        axes = {k: v for k, v in matrix.items() if k not in ("include", "exclude")}
        rows = [dict(zip(axes, vs)) for vs in itertools.product(*axes.values())]
        rows = [r for r in rows if not any(all(r.get(k) == v for k, v in ex.items()) for ex in matrix.get("exclude", []))]
        if "include" in matrix:
            if axes:
                raise ValueError("Extend matrix accounting before combining axes and include: " + name)
            rows = matrix["include"]
        allocations += len(rows)
        macos += sum(str(r.get("os", job.get("runs-on", ""))).startswith("macos") for r in rows)
        if any(r.get("bzlmod") is False or str(r.get("bazel_version", "")).startswith("7.") for r in rows):
            raise ValueError("Removed WORKSPACE/Bazel 7 matrix leg in " + name)
    if macos > 3:
        raise ValueError("Native macOS allocation budget exceeded: " + str(macos))
    return allocations, macos


if __name__ == "__main__":
    total, native = validate(json.load(sys.stdin))
    print("Workflow: {} jobs; {} native macOS allocations; all groups required.".format(total, native))
