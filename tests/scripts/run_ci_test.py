"""Regression tests for coverage-preserving CI grouping and failure handling."""

import contextlib
import io
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

from ci_suites import BASE_GROUPS, LINUX_GROUPS, MACOS_GROUPS, Scenario, scenarios
from run_ci import ResourceState, UnsafeShutdown, _wait_for_group_exit, execute_scenario, new_results_directory, owned_directory, publish_results, remove_owned_directory, run_group, terminate_scenario


class DriverTest(unittest.TestCase):
    def test_owned_read_only_outputs_are_removed_without_following_symlinks(self):
        for mode in (0o555, 0o000):
            with self.subTest(mode=oct(mode)), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                outside = root / "unrelated"
                outside.mkdir()
                sentinel = outside / "preserve"
                sentinel.write_text("untouched")
                sentinel.chmod(0o444)
                outside.chmod(0o555)
                with owned_directory(ResourceState(), dir=directory) as output:
                    owned = Path(output)
                    headers = owned / "make" / "gnu_gnulib_conditional_hdrs"
                    headers.mkdir(parents=True)
                    (headers / "config.h").write_text("generated")
                    (headers / "config.h").chmod(0o444)
                    (headers / "outside").symlink_to(outside, target_is_directory=True)
                    headers.chmod(mode)
                    headers.parent.chmod(0o555)
                self.assertFalse(owned.exists())
                self.assertEqual(sentinel.read_text(), "untouched")
                self.assertEqual(sentinel.stat().st_mode & 0o777, 0o444)
                self.assertEqual(outside.stat().st_mode & 0o777, 0o555)

    def test_cleanup_does_not_hide_other_filesystem_errors(self):
        error = OSError("filesystem I/O failure")
        with tempfile.TemporaryDirectory() as directory:
            def fail(path, *, onerror):
                onerror(os.open, str(path), (OSError, error, None))

            with mock.patch("run_ci.shutil.rmtree", side_effect=fail), mock.patch("run_ci.os.chmod") as chmod:
                with self.assertRaises(OSError) as raised:
                    remove_owned_directory(directory)
                self.assertIs(raised.exception, error)
                chmod.assert_not_called()

    def test_cleanup_permission_repair_is_bounded(self):
        error = PermissionError("persistent ACL denial")
        with tempfile.TemporaryDirectory() as directory:
            def fail(path, *, onerror):
                onerror(os.open, str(path), (PermissionError, error, None))

            with mock.patch("run_ci.shutil.rmtree", side_effect=fail) as remove:
                with self.assertRaises(PermissionError) as raised:
                    remove_owned_directory(directory)
                self.assertIs(raised.exception, error)
                self.assertEqual(remove.call_count, 2)

    def test_cancelled_snapshot_write_preserves_published_results(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            previous = [{"scenario": "completed", "result": "failed"}]
            publish_results(output, previous)
            original_write = Path.write_text

            def interrupted_write(path, text):
                original_write(path, text[:5])
                raise KeyboardInterrupt

            with mock.patch.object(Path, "write_text", interrupted_write):
                with self.assertRaises(KeyboardInterrupt):
                    publish_results(output, previous + [{"scenario": "next"}])
            self.assertEqual(json.loads((output / "results.json").read_text()), previous)
            self.assertFalse((output / "results.json.tmp").exists())

    def test_snapshot_publication_is_atomic_and_cleans_unpublished_file(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            previous = [{"scenario": "completed", "result": "failed"}]
            following = previous + [{"scenario": "unsafe", "process_group_id": 12345}]
            publish_results(output, previous)
            with mock.patch.object(Path, "replace", side_effect=SystemExit(143)):
                with self.assertRaises(SystemExit):
                    publish_results(output, following)
            self.assertEqual(json.loads((output / "results.json").read_text()), previous)
            self.assertFalse((output / "results.json.tmp").exists())
            publish_results(output, following)
            self.assertEqual(json.loads((output / "results.json").read_text()), following)
            self.assertFalse((output / "results.json.tmp").exists())

    def test_invocations_do_not_overwrite_earlier_results(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            first = new_results_directory(root, "macos", "quick")
            (first / "results.json").write_text("original failure")
            (first / "first.log").write_text("original log")
            second = new_results_directory(root, "macos", "quick")
            (second / "results.json").write_text("selected rerun passes")
            self.assertNotEqual(first, second)
            self.assertEqual((first / "results.json").read_text(), "original failure")
            self.assertEqual((first / "first.log").read_text(), "original log")
            self.assertFalse((second / "first.log").exists())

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

    def test_signalled_child_does_not_cancel_independent_scenarios(self):
        results, calls = self.run_cases(
            [Scenario("killed", ("first",)), Scenario("next", ("second",))], (-signal.SIGKILL, 0))
        self.assertEqual([r["result"] for r in results], ["failed", "passed"])
        self.assertEqual(results[0]["exit_code"], -signal.SIGKILL)
        self.assertEqual(len(calls), 2)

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

    def test_resource_lifetimes_follow_confirmed_shutdown(self):
        for status, uncertain in ((0, False), (1, False), (KeyboardInterrupt(), False),
                                  (KeyboardInterrupt(), True), (UnsafeShutdown("still alive"), True)):
            with self.subTest(status=status, uncertain=uncertain), tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                root = Path(directory)
                sentinel = root / "unrelated"
                sentinel.write_text("preserve")
                owned = []

                def execute(command, **kwargs):
                    env = kwargs["env"]
                    self.assertEqual(env["TEST_BAZELISK_DIR"], env["TEST_REPOSITORY_CACHE"])
                    for key in ("TEST_BAZEL_OUTPUT_ROOT", "TEST_REPOSITORY_CACHE"):
                        path = Path(env[key])
                        self.assertEqual(path.stat().st_mode & 0o777, 0o700)
                        (path / "marker").write_text("owned")
                        owned.append(path)
                    if uncertain:
                        kwargs["resources"].uncertain = True
                        kwargs["resources"].group_id = 12345
                    if isinstance(status, BaseException):
                        raise status
                    return subprocess.CompletedProcess(command, status)

                cases = [Scenario("one", ("test",))]
                if isinstance(status, BaseException):
                    cases.append(Scenario("must-not-run", ("second",)))
                kwargs = dict(execute=execute, environ={"CI_BAZEL_TEMP_ROOT": directory})
                if isinstance(status, BaseException):
                    with self.assertRaises(type(status)):
                        run_group(cases, root / "logs", **kwargs)
                else:
                    run_group(cases, root / "logs", **kwargs)
                self.assertEqual(len(owned), 2)
                for path in owned:
                    self.assertEqual(path.exists(), uncertain)
                self.assertEqual(sentinel.read_text(), "preserve")
                if uncertain:
                    record = json.loads((root / "logs/results.json").read_text())[0]
                    self.assertEqual(record["result"], "failed" if isinstance(status, UnsafeShutdown) else "cancelled")
                    self.assertTrue(record["unsafe_shutdown"])
                    self.assertEqual(record["process_group_id"], 12345)


@unittest.skipUnless(hasattr(os, "killpg") and hasattr(os, "fork"), "POSIX process groups")
class ProcessGroupTest(unittest.TestCase):
    launcher = r'''
import os, signal, sys, time
pid = os.fork()
if pid == 0:
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    with open(sys.argv[1], "w") as file:
        file.write(str(os.getpid()))
    while True:
        signal.pause()
while not os.path.exists(sys.argv[1]):
    time.sleep(0.01)
if sys.argv[2] != "active":
    sys.exit(int(sys.argv[2]))
while True:
    signal.pause()
'''

    def test_completed_shell_cannot_leave_children_running(self):
        for code in (0, 7):
            with self.subTest(exit_code=code), tempfile.TemporaryDirectory() as directory:
                ready = Path(directory) / "child.pid"
                process = subprocess.Popen([sys.executable, "-c", self.launcher, str(ready), str(code)],
                                           start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                resources = ResourceState()
                try:
                    self.assertEqual(process.wait(timeout=5), code)
                    with mock.patch("run_ci.subprocess.Popen", return_value=process), mock.patch(
                        "run_ci.terminate_scenario", side_effect=lambda p, **kw: terminate_scenario(p, timeout=1, **kw)
                    ):
                        self.assertEqual(execute_scenario(("probe",), resources=resources).returncode, code)
                    self.assertFalse(resources.uncertain)
                    with self.assertRaises(ProcessLookupError):
                        os.killpg(process.pid, 0)
                finally:
                    terminate_scenario(process, timeout=1)

    def test_failed_exec_does_not_leave_an_uncertain_process(self):
        resources = ResourceState()
        with mock.patch("run_ci.subprocess.Popen", side_effect=FileNotFoundError):
            with self.assertRaises(FileNotFoundError):
                execute_scenario(("missing",), resources=resources)
        self.assertFalse(resources.uncertain)

    def test_interrupted_spawn_keeps_resources_until_shutdown_is_known(self):
        resources = ResourceState()
        with mock.patch("run_ci.subprocess.Popen", side_effect=KeyboardInterrupt):
            with self.assertRaises(KeyboardInterrupt):
                execute_scenario(("interrupted",), resources=resources)
        self.assertTrue(resources.uncertain)

    def test_unconfirmed_startup_error_is_fatal_and_retains_resources(self):
        resources = ResourceState()
        with mock.patch("run_ci.subprocess.Popen", side_effect=OSError("unknown startup state")):
            with self.assertRaisesRegex(UnsafeShutdown, "group ID was confirmed"):
                execute_scenario(("interrupted",), resources=resources)
        self.assertTrue(resources.uncertain)
        self.assertIsNone(resources.group_id)

    def test_shutdown_catches_children_after_leader_exits(self):
        for mode in ("active", "exited"):
            with self.subTest(leader=mode), tempfile.TemporaryDirectory() as directory:
                ready = Path(directory) / "child.pid"
                process = subprocess.Popen([sys.executable, "-c", self.launcher, str(ready), "0" if mode == "exited" else mode],
                                           start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                try:
                    deadline = time.monotonic() + 5
                    while not ready.exists() or not ready.read_text():
                        if time.monotonic() >= deadline:
                            self.fail("Child did not become ready")
                        time.sleep(0.01)
                    child = int(ready.read_text())
                    if mode == "exited":
                        self.assertEqual(process.wait(timeout=5), 0)
                    terminate_scenario(process, timeout=1)
                    with self.assertRaises(ProcessLookupError):
                        os.killpg(process.pid, 0)
                    with self.assertRaises(ProcessLookupError):
                        os.kill(child, 0)
                finally:
                    terminate_scenario(process, timeout=1)

    def test_zombie_only_group_waits_for_external_reaper(self):
        process = subprocess.Popen([sys.executable, "-c", "pass"], start_new_session=True,
                                   stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        reaper = None
        try:
            # EOF proves exit is underway, without wait()/poll() reaping it.
            process.stdout.read()
            process.stdout.close()

            def reap_later():
                time.sleep(0.2)
                process.wait(timeout=5)

            reaper = threading.Thread(target=reap_later)
            reaper.start()
            # Model a descendant reaped by someone else, not the group leader
            # that the driver's process.poll() can reap itself.
            self.assertTrue(_wait_for_group_exit(mock.Mock(pid=process.pid), timeout=5))
        finally:
            process.wait(timeout=5)
            if reaper:
                reaper.join(timeout=5)

    def test_failed_group_shutdown_is_fatal(self):
        process = mock.Mock(pid=12345)
        for denied in (None, PermissionError):
            with self.subTest(signal_error=denied), mock.patch("run_ci.os.killpg", side_effect=denied) as killpg, mock.patch(
                "run_ci._wait_for_group_exit", return_value=False
            ):
                with self.assertRaisesRegex(SystemExit, "did not exit after SIGKILL"):
                    terminate_scenario(process, timeout=0)
                self.assertEqual(killpg.call_args_list, [mock.call(12345, signal.SIGTERM), mock.call(12345, signal.SIGKILL)])

    def test_permission_denied_probe_does_not_mean_group_is_gone(self):
        process = mock.Mock(pid=12345)
        with mock.patch("run_ci.os.killpg", side_effect=[PermissionError, ProcessLookupError]) as killpg, mock.patch("run_ci.time.sleep"):
            self.assertTrue(_wait_for_group_exit(process, timeout=1))
            self.assertEqual(killpg.call_count, 2)

    def test_permission_denied_probe_times_out_if_group_remains(self):
        process = mock.Mock(pid=12345)
        with mock.patch("run_ci.os.killpg", side_effect=PermissionError):
            self.assertFalse(_wait_for_group_exit(process, timeout=0))

    def test_permission_denied_signal_still_waits_for_reaping(self):
        process = mock.Mock(pid=12345)
        with mock.patch("run_ci.os.killpg", side_effect=[PermissionError, PermissionError, ProcessLookupError]), mock.patch("run_ci.time.sleep"):
            terminate_scenario(process, timeout=1)
            process.wait.assert_called_once_with(timeout=1)

    def test_cancellation_is_deferred_until_bounded_drain_finishes(self):
        for first in (signal.SIGINT, signal.SIGTERM):
            for fatal in (False, True):
                with self.subTest(first=first, fatal=fatal):
                    events = []

                    def cancel(sig, _):
                        events.append("cancel")
                        if sig == signal.SIGINT:
                            raise KeyboardInterrupt
                        raise SystemExit(143)

                    original = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM)}

                    def wait_group(*_):
                        events.append("wait")
                        # Includes a first interrupt during ordinary cleanup
                        # and repeated interrupts before SIGKILL escalation.
                        signal.raise_signal(first)
                        signal.raise_signal(signal.SIGTERM)
                        return events.count("wait") == 2 and not fatal

                    process = mock.Mock(pid=12345)
                    process.wait.side_effect = lambda **_: events.append("reaped")
                    resources = ResourceState()
                    expected = UnsafeShutdown if fatal else (KeyboardInterrupt if first == signal.SIGINT else SystemExit)
                    try:
                        for sig in original:
                            signal.signal(sig, cancel)
                        with mock.patch("run_ci.os.killpg") as killpg, mock.patch("run_ci._wait_for_group_exit", side_effect=wait_group):
                            with self.assertRaises(expected):
                                terminate_scenario(process, timeout=0, resources=resources)
                        for sig in original:
                            self.assertIs(signal.getsignal(sig), cancel)
                    finally:
                        for sig, handler in original.items():
                            signal.signal(sig, handler)
                    self.assertEqual(killpg.call_args_list, [mock.call(12345, signal.SIGTERM), mock.call(12345, signal.SIGKILL)])
                    self.assertEqual(resources.uncertain, fatal)
                    if fatal:
                        self.assertNotIn("cancel", events)
                    else:
                        self.assertEqual(events[-2:], ["reaped", "cancel"])

    def test_spawn_and_cleanup_handoffs_cannot_skip_the_drain(self):
        # Deliver real signals exactly inside each previously unprotected
        # handoff. No real process is signalled except this owned test process.
        for location in ("spawn", "wait", "normal-cleanup", "repeat-cleanup"):
            with self.subTest(location=location):
                events = []
                resources = ResourceState()
                process = mock.Mock(pid=12345, returncode=0)
                previous = signal.getsignal(signal.SIGTERM)

                def cancel(*_):
                    events.append("cancel")
                    raise SystemExit(143)

                def spawn(*_, **__):
                    if location == "spawn":
                        signal.raise_signal(signal.SIGTERM)
                    events.append("spawn-return")
                    return process

                def communicate():
                    if location in ("wait", "repeat-cleanup"):
                        signal.raise_signal(signal.SIGTERM)
                    return None, None

                process.communicate.side_effect = communicate
                real_terminate = terminate_scenario

                def enter_cleanup(p, **kwargs):
                    if location in ("normal-cleanup", "repeat-cleanup"):
                        signal.raise_signal(signal.SIGTERM)
                    events.append("cleanup-entry")
                    real_terminate(p, timeout=0, **kwargs)

                def drain(p, _):
                    self.assertTrue(resources.uncertain)
                    self.assertEqual(resources.group_id, p.pid)
                    events.append("drained")

                try:
                    signal.signal(signal.SIGTERM, cancel)
                    with mock.patch("run_ci.subprocess.Popen", side_effect=spawn), mock.patch(
                        "run_ci.terminate_scenario", side_effect=enter_cleanup
                    ), mock.patch("run_ci._drain_process_group", side_effect=drain):
                        with self.assertRaises(SystemExit) as interrupted:
                            execute_scenario(("probe",), resources=resources)
                    self.assertEqual(interrupted.exception.code, 143)
                    self.assertEqual(events, ["spawn-return", "cleanup-entry", "drained", "cancel"])
                    self.assertFalse(resources.uncertain)
                    self.assertIsNone(resources.group_id)
                    if location == "spawn":
                        process.communicate.assert_not_called()
                finally:
                    signal.signal(signal.SIGTERM, previous)

    def test_returning_handler_cannot_turn_deferred_cancellation_into_success(self):
        events = []
        process = mock.Mock(pid=12345, returncode=0)
        process.communicate.return_value = (None, None)
        resources = ResourceState()
        previous = signal.getsignal(signal.SIGTERM)

        def drain(*_):
            signal.raise_signal(signal.SIGTERM)
            events.append("drained")

        try:
            signal.signal(signal.SIGTERM, lambda *_: events.append("replayed"))
            with mock.patch("run_ci.subprocess.Popen", return_value=process), mock.patch("run_ci._drain_process_group", side_effect=drain):
                with self.assertRaises(SystemExit) as cancelled:
                    execute_scenario(("probe",), resources=resources)
            self.assertEqual(cancelled.exception.code, 143)
            self.assertEqual(events, ["drained", "replayed"])
            self.assertFalse(resources.uncertain)
            self.assertIsNone(resources.group_id)
        finally:
            signal.signal(signal.SIGTERM, previous)


class InventoryTest(unittest.TestCase):
    def test_internal_checks_retain_all_bazel_versions_on_both_hosts(self):
        for host in ("linux", "macos"):
            cases = [c for c in scenarios(host, "quick") if c.name.startswith("internal-")]
            self.assertEqual({c.bazel for c in cases}, {"8.*", "9.*", "latest"})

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

    def test_reproducibility_on_all_three_hosts(self):
        arm = scenarios("linux", "arm64")
        self.assertEqual([case.name for case in arm], ["reproducibility"])
        for host in ("linux", "macos"):
            self.assertIn(arm[0], scenarios(host, "distributions"))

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
            env = dict(os.environ, BAZELISK_BINARY=str(client), TEST_BAZEL_OUTPUT_ROOT=directory,
                       BAZEL_JVM_HEAP_MB="1024")
            wrapper = Path(__file__).with_name("bazel_batch.sh")
            version = subprocess.check_output(["bash", str(wrapper), "--version"], env=env, text=True)
            self.assertEqual(version.splitlines(), ["--version"])
            command = subprocess.check_output(["bash", str(wrapper), "test", "//:all"], env=env, text=True)
            self.assertEqual(command.splitlines(), ["--batch", "--host_jvm_args=-Xmx1024m",
                                                   "--output_user_root=" + directory, "test", "//:all"])
            env["BAZEL_JVM_HEAP_MB"] = "512"
            command = subprocess.check_output(["bash", str(wrapper), "test", "//:all"], env=env, text=True)
            self.assertIn("--host_jvm_args=-Xmx512m", command.splitlines())


if __name__ == "__main__":
    unittest.main()
