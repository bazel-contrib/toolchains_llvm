"""Regression tests for coverage-preserving CI grouping and failure handling."""

import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from ci_suites import BASE_GROUPS, LINUX_GROUPS, MACOS_GROUPS, Scenario, scenarios
from run_ci import run_group


class DriverTest(unittest.TestCase):
    def run_cases(self, cases, codes=(), resolver=lambda version, _: version):
        calls = []
        statuses = iter(codes)

        def execute(command, **kwargs):
            calls.append((command, kwargs["env"]))
            return subprocess.CompletedProcess(command, next(statuses, 0))

        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()):
            output = Path(directory)
            results = run_group(cases, output, resolver=resolver, execute=execute, environ={})
            self.assertEqual(json.loads((output / "results.json").read_text()), results)
        return results, calls

    def test_failure_does_not_skip_independent_scenarios(self):
        results, calls = self.run_cases([Scenario("first", ("a",)), Scenario("second", ("b",))], (1, 0))
        self.assertEqual([r["result"] for r in results], ["failed", "passed"])
        self.assertEqual(len(calls), 2)
        self.assertEqual(calls[0][1]["BAZEL_BATCH"], "1")
        self.assertEqual(calls[0][1]["BAZEL_JVM_HEAP_MB"], "1024")

    def test_aliases_only_deduplicate_same_binary_command_and_environment(self):
        cases = [Scenario("nine", ("test",), "9.*"), Scenario("latest", ("test",), "latest"),
                 Scenario("flags", ("test",), "latest", {"FLAGS": "different"}),
                 Scenario("other", ("other",), "latest")]
        results, calls = self.run_cases(cases, resolver=lambda *_: "9.3.3")
        self.assertEqual([r["result"] for r in results], ["passed", "duplicate", "passed", "passed"])
        self.assertEqual(len(calls), 3)

    def test_distinct_latest_is_not_skipped(self):
        results, calls = self.run_cases(
            [Scenario("nine", ("test",), "9.*"), Scenario("latest", ("test",), "latest")],
            resolver=lambda v, _: "9.3.3" if v == "9.*" else "10.0.0")
        self.assertEqual(len(calls), 2)
        self.assertEqual([r["resolved_bazel"] for r in results], ["9.3.3", "10.0.0"])

    def test_resolution_failure_is_recorded_and_other_versions_run(self):
        def resolver(version, _):
            if version == "broken":
                raise RuntimeError("cannot resolve")
            return version
        results, calls = self.run_cases(
            [Scenario("bad", ("test",), "broken"), Scenario("good", ("test",), "9.3.3")], resolver=resolver)
        self.assertEqual([r["result"] for r in results], ["failed", "passed"])
        self.assertEqual(len(calls), 1)

    def test_cancellation_stops_the_group(self):
        def cancel(*_, **__):
            raise KeyboardInterrupt
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(KeyboardInterrupt):
                run_group([Scenario("cancelled", ("test",)), Scenario("must-not-run", ("test",))],
                          Path(directory), execute=cancel, environ={})
            results = json.loads((Path(directory) / "results.json").read_text())
            self.assertEqual([r["result"] for r in results], ["cancelled"])


class InventoryTest(unittest.TestCase):
    def test_native_macos_job_budget_and_unique_names(self):
        self.assertEqual(len(MACOS_GROUPS), len(set(MACOS_GROUPS)))
        self.assertLessEqual(len(MACOS_GROUPS), 3)
        for host, groups in (("linux", LINUX_GROUPS), ("macos", MACOS_GROUPS)):
            for group in groups:
                cases = scenarios(host, group)
                self.assertTrue(cases)
                self.assertEqual(len(cases), len({case.name for case in cases}))
                self.assertFalse(any(c.bazel.startswith("7.") for c in cases))
                self.assertFalse(any("USE_BZLMOD" in c.env for c in cases))

    def test_native_regrouping_preserves_every_scenario(self):
        before = [case for group in BASE_GROUPS for case in scenarios("macos", group)]
        after = [case for group in MACOS_GROUPS for case in scenarios("macos", group)]
        retained = [case for case in after if not case.name.startswith("darwin-sdk-execution-")]
        self.assertCountEqual(before, retained)
        self.assertEqual(len(after) - len(retained), 3)
        self.assertEqual({case.bazel for case in scenarios("linux", "darwin-guest")}, {"8.*", "9.*", "latest"})

    def test_preserve_archive_boundaries_and_legacy_layout(self):
        for host in ("linux", "macos"):
            cases = scenarios(host, "distributions")
            self.assertTrue(any(c.bazel == "9.2.0" and c.env.get("EXPECTED_LLVM_ARCHIVE_SUFFIX") == ".tar.xz" for c in cases))
            self.assertTrue(any(c.bazel == "9.3.0" and c.env.get("EXPECTED_LLVM_ARCHIVE_SUFFIX") == ".tar.zst" for c in cases))
            self.assertTrue(any(c.bazel == "8.*" and "hermetic" in c.name for c in cases))
        self.assertTrue(any(c.bazel == "8.*" for c in scenarios("linux", "cross") if "msan-catalog" in c.name))
        self.assertTrue(any(c.bazel == "8.*" for c in scenarios("macos", "linkers") if "thin-lto" in c.name))

    def test_all_linux_stdlib_variants_remain(self):
        for stdlib in ("libc++", "stdc++", "dynamic-stdc++"):
            cases = scenarios("linux", "external-" + stdlib)
            self.assertEqual({c.bazel for c in cases}, {"8.*", "9.*", "latest"})
            self.assertEqual({c.env["TEST_STDLIB"] for c in cases}, {stdlib})

    def test_manual_and_module_mold_are_independent_scenarios(self):
        cases = scenarios("linux", "linkers")
        for mode in ("module", "manual"):
            selected = [c for c in cases if c.name.startswith("mold-" + mode + "-")]
            self.assertEqual({c.bazel for c in selected}, {"8.*", "9.*", "latest"})
            self.assertEqual({c.command[-1] for c in selected}, {"mold_" + mode})

    def test_native_sdk_probe_is_an_additional_single_scenario(self):
        cases = scenarios("macos", "linkers")
        self.assertEqual(sum(c.name == "packaged-sdk-compatibility" for c in cases), 1)
        self.assertFalse(any(c.name == "packaged-sdk-compatibility" for c in scenarios("linux", "linkers")))

    def test_unknown_suites_fail_instead_of_silently_skipping(self):
        for host, group in (("linux", "typo"), ("macos", "msan"), ("macos", "external-stdc++"), ("windows", "core9")):
            with self.assertRaises(ValueError):
                scenarios(host, group)


class BatchWrapperTest(unittest.TestCase):
    def test_shared_download_cache_does_not_retain_extracted_repositories(self):
        helper = Path(__file__).with_name("bazel.sh")
        # Exercise the real shell helper without downloading Bazelisk or needing
        # an Apple SDK. Only its host/checksum/download discovery is mocked.
        shell = r'''
uname() { if [[ ${1:-} == -m ]]; then echo x86_64; else echo Linux; fi; }
sha256sum() { echo "${bazelisk_sha}  $1"; }
curl() {
  while [[ $# -gt 0 ]]; do
    if [[ $1 == -o ]]; then shift; printf '#!/bin/sh\n' > "$1"; return; fi
    shift
  done
  return 1
}
source "$1"
printf '%s\n' "${common_test_args[@]}"
'''
        with tempfile.TemporaryDirectory() as directory:
            env = dict(os.environ, TMPDIR=directory, TEST_REPOSITORY_CACHE=directory + "/downloads")
            args = subprocess.check_output(["bash", "-c", shell, "bash", str(helper)], env=env, text=True).splitlines()
            self.assertIn("--repository_cache=" + directory + "/downloads", args)
            self.assertIn("--repo_contents_cache=", args)
            env.pop("TEST_REPOSITORY_CACHE")
            args = subprocess.check_output(["bash", "-c", shell, "bash", str(helper)], env=env, text=True).splitlines()
            self.assertFalse(any(a.startswith(("--repository_cache=", "--repo_contents_cache=")) for a in args))

    def test_local_scenario_filter_rejects_typos_without_downloads(self):
        driver = Path(__file__).with_name("run_ci.py")
        listed = subprocess.check_output([sys.executable, str(driver), "linux", "linkers", "--list", "--scenario", "mold-module-8"], text=True)
        self.assertEqual([c["name"] for c in json.loads(listed)], ["mold-module-8"])
        bad = subprocess.run([sys.executable, str(driver), "linux", "linkers", "--list", "--scenario", "typo"],
                             text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual(bad.returncode, 2)
        self.assertIn("Unknown scenarios", bad.stderr)

    def test_version_and_command_startup_options(self):
        with tempfile.TemporaryDirectory() as directory:
            client = Path(directory) / "fake-bazelisk"
            client.write_text("#!/bin/sh\nprintf '%s\\n' \"$@\"\n")
            client.chmod(0o755)
            env = dict(os.environ, BAZELISK_BINARY=str(client), TEST_BAZEL_OUTPUT_ROOT=directory)
            wrapper = Path(__file__).with_name("bazel_batch.sh")
            version = subprocess.check_output(["bash", str(wrapper), "--version"], env=env, text=True)
            self.assertEqual(version.splitlines(), ["--version"])
            command = subprocess.check_output(["bash", str(wrapper), "test", "//:all"], env=env, text=True)
            self.assertEqual(command.splitlines(), ["--batch", "--host_jvm_args=-Xmx1024m",
                                                   "--output_user_root=" + directory, "test", "//:all"])


if __name__ == "__main__":
    unittest.main()
