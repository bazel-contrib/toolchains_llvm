#!/usr/bin/env python3
"""Run grouped CI scenarios without losing independent failures or their logs."""

import argparse
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time

from ci_suites import scenarios

ROOT = Path(__file__).resolve().parents[2]


def resolve_bazel(selection, env):
    result = subprocess.run(
        ["bash", "-c", 'source tests/scripts/bazel.sh; "${bazel}" --version'],
        cwd=ROOT, env=dict(env, USE_BAZEL_VERSION=selection),
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=True,
    )
    match = re.search(r"^bazel ([^\s]+)$", result.stdout, re.MULTILINE)
    if not match:
        raise RuntimeError("Cannot resolve Bazel " + selection + ": " + result.stdout)
    return match.group(1)


def execute_scenario(command, **kwargs):
    process = subprocess.Popen(command, start_new_session=True, **kwargs)
    try:
        return subprocess.CompletedProcess(command, process.wait())
    finally:
        # A successful or killed shell can leave its children alive too. No
        # scenario may retain writers when its temporary outputs are removed.
        terminate_scenario(process)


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


def terminate_scenario(process, timeout=10):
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
    raise SystemExit("Scenario process group {} did not exit after SIGKILL".format(process.pid))


def new_results_directory(root, host, group):
    group_root = root / (host + "-" + group)
    group_root.mkdir(parents=True, exist_ok=True)
    # Retain independent full/selected/overlapping runs without stale logs or
    # overwriting an earlier failure's results.json.
    return Path(tempfile.mkdtemp(prefix="run-", dir=group_root))


def run_group(cases, output, *, resolver=resolve_bazel, execute=execute_scenario, environ=None):
    # Share checksum-keyed compressed downloads, not giant extracted compilers.
    # Everything in this directory belongs to this invocation and is reclaimed.
    env = dict(os.environ if environ is None else environ)
    temporary_root = env.get("CI_BAZEL_TEMP_ROOT") or env.get("RUNNER_TEMP")
    with tempfile.TemporaryDirectory(prefix="llvm-ci-downloads-", dir=temporary_root) as downloads:
        env["TEST_REPOSITORY_CACHE"] = downloads
        return _run_group(cases, output, resolver=resolver, execute=execute, environ=env)


def _run_group(cases, output, *, resolver, execute, environ):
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
                with tempfile.TemporaryDirectory(prefix="llvm-ci-output-", dir=temporary_root) as output_root, logfile.open("w") as log:
                    case_env["TEST_BAZEL_OUTPUT_ROOT"] = output_root
                    result = execute(case.command, cwd=ROOT, env=case_env, stdout=log, stderr=subprocess.STDOUT)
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
        except (KeyboardInterrupt, SystemExit) as error:
            record["result"] = "cancelled"
            if str(error):
                record["error"] = str(error)
            raise
        finally:
            record["seconds"] = round(time.monotonic() - started, 2)
            results.append(record)
            (output / "results.json").write_text(json.dumps(results, indent=2) + "\n")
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
