#!/usr/bin/env python3
"""Run grouped CI scenarios without losing independent failures or their logs."""

import argparse
from contextlib import contextmanager, nullcontext
from functools import partial
import json
import os
from pathlib import Path
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import threading
import time

from ci_suites import scenarios

ROOT = Path(__file__).resolve().parents[2]


class UnsafeShutdown(SystemExit):
    """Stop without reclaiming directories whose users may still be alive."""


class ResourceState:
    def __init__(self):
        self.uncertain = False
        self.group_id = None


class _CancellationRequested(BaseException):
    pass


class _CancellationControl:
    def __init__(self):
        self.pending = None
        self.interruptible = False

    def receive(self, sig, frame):
        if self.pending is None:
            self.pending = (sig, frame)
        if self.interruptible:
            # Switch before raising: a repeat signal cannot interrupt entry
            # to the already-registered finally/drain path.
            self.interruptible = False
            raise _CancellationRequested

    def activate(self):
        self.interruptible = True
        if self.pending is not None:
            self.interruptible = False
            raise _CancellationRequested

    def defer(self):
        self.interruptible = False


@contextmanager
def owned_directory(resources, **kwargs):
    directory = tempfile.mkdtemp(**kwargs)
    try:
        yield directory
    except UnsafeShutdown:
        resources.uncertain = True
        raise
    finally:
        if resources.uncertain:
            print("Retaining {}: process-group shutdown is unconfirmed".format(directory), file=sys.stderr, flush=True)
        else:
            remove_owned_directory(directory)


def remove_owned_directory(directory):
    # Bazel/tree artifacts can contain read-only generated directories. Repair
    # only an owned tree after its processes have drained, never link targets.
    root = Path(directory)
    retried = set()

    def writable_directory(path):
        mode = path.lstat().st_mode
        if stat.S_ISDIR(mode):
            os.chmod(path, mode | stat.S_IRWXU, follow_symlinks=False)

    def retry(function, path, exception):
        error = exception[1]
        key = (function, str(path))
        if not isinstance(error, PermissionError) or key in retried:
            raise error
        retried.add(key)
        path = Path(path)
        path.relative_to(root)  # Do not change permissions outside this tree.
        if path != root:
            writable_directory(path.parent)
        if function in (os.unlink, os.rmdir):
            function(path)
        elif function in (os.open, os.scandir, os.listdir):
            writable_directory(path)
            shutil.rmtree(path, onerror=retry)
        else:
            raise error

    shutil.rmtree(root, onerror=retry)


@contextmanager
def cancellation_control():
    # Install before spawn and keep one controller through wait and drain.
    control = _CancellationControl()
    if threading.current_thread() is not threading.main_thread():
        yield control
        return
    previous = {sig: signal.getsignal(sig) for sig in (signal.SIGINT, signal.SIGTERM)}
    unsafe = False
    try:
        for sig, handler in previous.items():
            if handler is not None and handler != signal.SIG_IGN:
                signal.signal(sig, control.receive)
        try:
            yield control
        except _CancellationRequested:
            pass
        except UnsafeShutdown:
            unsafe = True
            raise
    finally:
        for sig, handler in previous.items():
            if handler is not None:
                signal.signal(sig, handler)
        # A fatal drain error takes priority over pending cancellation. The
        # resource state is already marked unsafe before handlers are restored.
        if control.pending is not None and not unsafe:
            sig, frame = control.pending
            handler = previous[sig]
            if callable(handler):
                handler(sig, frame)
            elif handler == signal.SIG_DFL:
                signal.raise_signal(sig)
            # A consumed cancellation must stop even when a custom handler
            # returns, including requests received during deferred cleanup.
            raise SystemExit(128 + sig)


@contextmanager
def defer_cancellation():
    with cancellation_control():
        yield


def resolve_bazel(selection, env, resources=None):
    result = execute_scenario(
        ["bash", "-c", 'source tests/scripts/bazel.sh && "${bazel}" --version'],
        cwd=ROOT, env=dict(env, USE_BAZEL_VERSION=selection), resources=resources,
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    if result.returncode:
        raise subprocess.CalledProcessError(result.returncode, result.args, output=result.stdout)
    match = re.search(r"^bazel ([^\s]+)$", result.stdout, re.MULTILINE)
    if not match:
        raise RuntimeError("Cannot resolve Bazel " + selection + ": " + result.stdout)
    return match.group(1)


def execute_scenario(command, resources=None, **kwargs):
    with cancellation_control() as control:
        process = None
        # Register cleanup before creating the detached session. Signals are
        # deferred until Popen returns and its group ID has been recorded.
        try:
            if resources is not None:
                resources.uncertain = True
            try:
                process = subprocess.Popen(command, start_new_session=True, **kwargs)
            except FileNotFoundError:
                if resources is not None:
                    resources.uncertain = False
                raise
            except OSError as error:
                # A generic startup error is not proof that no child exists.
                raise UnsafeShutdown("Process startup failed before a group ID was confirmed: {}".format(error)) from error
            if resources is not None:
                resources.group_id = process.pid
            control.activate()
            stdout, stderr = process.communicate()
            control.defer()
            return subprocess.CompletedProcess(command, process.returncode, stdout, stderr)
        except BaseException:
            control.defer()
            raise
        finally:
            if process is not None:
                terminate_scenario(process, resources=resources, control=control)


def _wait_for_group_exit(process, timeout):
    deadline = time.monotonic() + timeout
    while True:
        process.poll()  # Reap the leader, but also check for surviving children.
        try:
            os.killpg(process.pid, 0)
        except ProcessLookupError:
            return True
        except PermissionError:
            # Darwin can report EPERM for an unreaped zombie-only group.
            # It is not proof of exit: keep waiting, with the same deadline.
            pass
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.05)


def terminate_scenario(process, timeout=10, resources=None, control=None):
    if resources is not None:
        resources.uncertain = True
    with defer_cancellation() if control is None else nullcontext():
        try:
            _drain_process_group(process, timeout)
            if resources is not None:
                resources.uncertain = False
                resources.group_id = None
        except BaseException as error:
            if resources is not None:
                resources.uncertain = True
            if isinstance(error, UnsafeShutdown):
                raise
            raise UnsafeShutdown("Scenario process group {} could not be drained: {}".format(process.pid, error)) from error


def _drain_process_group(process, timeout):
    # The shell can exit before Bazel/its children. Signal and wait for the
    # session's process group even when the leader has already been reaped.
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, sig)
        except ProcessLookupError:
            process.wait(timeout=timeout)
            return
        except PermissionError:
            # The group may have become zombie-only before this signal.
            # A genuinely inaccessible live group must still time out/fail.
            pass
        if _wait_for_group_exit(process, timeout):
            process.wait(timeout=timeout)
            return
    # Do not start another heavyweight scenario after a failed shutdown.
    raise UnsafeShutdown("Scenario process group {} did not exit after SIGKILL".format(process.pid))


def new_results_directory(root, host, group):
    group_root = root / (host + "-" + group)
    group_root.mkdir(parents=True, exist_ok=True)
    # Retain independent full/selected/overlapping runs without stale logs or
    # overwriting an earlier failure's results.json.
    return Path(tempfile.mkdtemp(prefix="run-", dir=group_root))


def publish_results(output, results):
    # Each invocation owns this directory. Never truncate the last complete
    # snapshot: cancellation may interrupt either writing or publication.
    pending = output / "results.json.tmp"
    try:
        pending.write_text(json.dumps(results, indent=2) + "\n")
        pending.replace(output / "results.json")
    finally:
        pending.unlink(missing_ok=True)


def run_group(cases, output, *, resolver=resolve_bazel, execute=execute_scenario, environ=None):
    # Share checksum-keyed compressed downloads, not giant extracted compilers.
    # Everything belongs to this invocation. Failed drains retain their roots
    # for runner teardown/operator recovery, never delete under a live process.
    env = dict(os.environ if environ is None else environ)
    temporary_root = env.get("CI_BAZEL_TEMP_ROOT") or env.get("RUNNER_TEMP")
    resources = ResourceState()
    if resolver is resolve_bazel:
        resolver = partial(resolve_bazel, resources=resources)
    with owned_directory(resources, prefix="llvm-ci-downloads-", dir=temporary_root) as downloads:
        env["TEST_REPOSITORY_CACHE"] = downloads
        env["TEST_BAZELISK_DIR"] = downloads
        return _run_group(cases, output, resolver=resolver, execute=execute, environ=env, resources=resources)


def _run_group(cases, output, *, resolver, execute, environ, resources):
    env = dict(os.environ if environ is None else environ)
    # Bound each JVM and avoid retaining idle servers in several test workspaces.
    env.setdefault("BAZEL_BATCH", "1")
    env.setdefault("BAZEL_JVM_HEAP_MB", "1024")
    env.setdefault("TEST_JOBS", "4")
    env.setdefault("TEST_MEMORY_MB", "4096")
    output.mkdir(parents=True, exist_ok=True)
    results, resolved, seen = [], {}, set()
    for case in cases:
        case_env = dict(env, **case.env)
        started = time.monotonic()
        record = {"scenario": case.name, "requested_bazel": case.bazel, "command": list(case.command)}
        logfile = output / (re.sub(r"[^a-zA-Z0-9_.-]", "_", case.name) + ".log")
        print("::group::" + case.name, flush=True)
        try:
            if case.bazel:
                if case.bazel not in resolved:
                    resolved[case.bazel] = resolver(case.bazel, case_env)
                record["resolved_bazel"] = resolved[case.bazel]
                case_env["USE_BAZEL_VERSION"] = resolved[case.bazel]
            key = (case.command, record.get("resolved_bazel", ""), tuple(sorted(case.env.items())))
            if key in seen:
                record["result"] = "duplicate"
                print("Same command, configuration and resolved Bazel already tested; skipping alias.", flush=True)
            else:
                seen.add(key)
                print(json.dumps(record), flush=True)
                # Isolate output/install/contents caches so completed scenarios
                # cannot retain several unnecessary multi-GB LLVM extractions.
                temporary_root = env.get("CI_BAZEL_TEMP_ROOT") or env.get("RUNNER_TEMP")
                with owned_directory(resources, prefix="llvm-ci-output-", dir=temporary_root) as output_root, logfile.open("w") as log:
                    case_env["TEST_BAZEL_OUTPUT_ROOT"] = output_root
                    result = execute(case.command, resources=resources, cwd=ROOT, env=case_env, stdout=log, stderr=subprocess.STDOUT)
                record["exit_code"] = result.returncode
                record["result"] = "passed" if result.returncode == 0 else "failed"
                if result.returncode:
                    print(logfile.read_text(errors="replace")[-16000:], flush=True)
        except (OSError, RuntimeError, subprocess.CalledProcessError) as error:
            record.update(result="failed", error=str(error))
            if getattr(error, "stdout", None):
                logfile.write_text(error.stdout)
                print(error.stdout[-16000:], file=sys.stderr, flush=True)
            print(str(error), file=sys.stderr, flush=True)
        except UnsafeShutdown as error:
            resources.uncertain = True
            record.update(result="failed", error=str(error), unsafe_shutdown=True, process_group_id=resources.group_id)
            raise
        except (KeyboardInterrupt, SystemExit) as error:
            record["result"] = "cancelled"
            if resources.uncertain:
                record.update(unsafe_shutdown=True, process_group_id=resources.group_id)
            if str(error):
                record["error"] = str(error)
            raise
        finally:
            record["seconds"] = round(time.monotonic() - started, 2)
            results.append(record)
            publish_results(output, results)
            print("::endgroup::", flush=True)
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host", choices=("linux", "macos"))
    parser.add_argument("group")
    parser.add_argument("--scenario", action="append", default=[], help="Rerun selected named scenarios locally; CI runs the complete group")
    parser.add_argument("--list", action="store_true", help="Print scenarios without running or downloading anything")
    args = parser.parse_args()
    cases = scenarios(args.host, args.group)
    if args.scenario:
        unknown = set(args.scenario) - {case.name for case in cases}
        if unknown:
            parser.error("Unknown scenarios: " + ", ".join(sorted(unknown)))
        cases = [case for case in cases if case.name in args.scenario]
    if args.list:
        print(json.dumps([vars(case) for case in cases], indent=2))
        return 0
    # Cancellation must stop the driver, not turn into another scenario failure.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    output = new_results_directory(Path(os.environ.get("CI_RESULTS_DIR", ROOT / "ci-results")), args.host, args.group)
    print("Results directory: " + str(output), flush=True)
    results = run_group(cases, output)
    summary = "| Scenario | Bazel | Result | Seconds |\n| --- | --- | --- | --- |\n" + "".join(
        "| {} | {} | {} | {} |\n".format(r["scenario"], r.get("resolved_bazel", "—"), r["result"], r["seconds"]) for r in results)
    print(summary)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with Path(os.environ["GITHUB_STEP_SUMMARY"]).open("a") as file:
            file.write(summary)
    return int(any(r["result"] == "failed" for r in results))


if __name__ == "__main__":
    raise SystemExit(main())
