import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import verify_commits as verify


REPO = "example/tools"
HEAD = "a" * 40
SOURCE = {"id": 12, "full_name": "example/tools"}
PR = {"number": 10, "state": "open", "head": {"sha": HEAD, "ref": "dev/change", "repo": SOURCE},
      "base": {"ref": "master", "sha": "b" * 40},
      "user": {"login": "submitter"}, "commits": 1, "changed_files": 1}
RUN = {"event": "pull_request", "path": ".github/workflows/tests.yml", "head_repository": SOURCE,
       "head_branch": PR["head"]["ref"], "head_sha": HEAD, "pull_requests": [PR]}


def commit(sha=HEAD, state="VALID", author="contributor"):
    signature = None if state is None else {"isValid": state == "VALID", "state": state}
    return {"commit": {"oid": sha, "signature": signature, "author": {"user": {"login": author} if author else None}}}


def page(*nodes, head=HEAD, total=1, more=False):
    commits = {"totalCount": total, "nodes": nodes, "pageInfo": {"hasNextPage": more}}
    return {"data": {"repository": {"pullRequest": {"headRefOid": head, "commits": commits}}}}


class VerificationTest(unittest.TestCase):
    def test_associated_pr_is_rechecked_against_current_state(self):
        for current in (dict(PR, state="closed"), dict(PR, base={"ref": "unrelated"}),
                        dict(PR, head=dict(PR["head"], sha="b" * 40)),
                        dict(PR, head=dict(PR["head"], ref="other")),
                        dict(PR, head=dict(PR["head"], repo=None)),
                        dict(PR, head=dict(PR["head"], repo={"id": 13}))):
            with self.subTest(current=current), patch.object(verify, "get", return_value=current):
                self.assertIsNone(verify.feedback_pr(REPO, RUN))

    def test_only_pr_tests_runs_can_trigger_feedback(self):
        with patch.object(verify, "get") as api, patch.object(verify, "pages") as pages:
            for run in (dict(RUN, event="push"), dict(RUN, path=".github/workflows/other.yml"),
                        dict(RUN, head_repository=None), dict(RUN, head_sha="b" * 40)):
                self.assertIsNone(verify.feedback_pr(REPO, run))
            api.assert_not_called()
            pages.assert_not_called()

    def test_fork_lookup_requires_an_unambiguous_match(self):
        fork = {"id": 13, "full_name": "fork/tools"}
        run = dict(RUN, head_repository=fork, pull_requests=[])
        pr = dict(PR, head=dict(PR["head"], repo=fork))
        with patch.object(verify, "pages", return_value=[[PR], [pr]]) as listings, \
                patch.object(verify, "get", return_value=pr) as get:
            self.assertEqual(verify.feedback_pr(REPO, run), pr)
            self.assertIn("head=fork%3Adev%2Fchange", listings.call_args.args[0])
            get.assert_called_once_with("repos/example/tools/pulls/10")
            listings.return_value = [[pr, dict(pr, number=11)]]
            self.assertIsNone(verify.feedback_pr(REPO, run))
            get.assert_called_once()

    def test_old_release_branch_without_gate_is_skipped(self):
        old = dict(PR, base={"ref": "RELEASE_1_15", "sha": "b" * 40})
        with patch.object(verify, "get", side_effect=[old, [{"name": "tests.yml"}]]):
            self.assertIsNone(verify.feedback_pr(REPO, RUN))

    def test_entire_history_including_unsigned_middle_and_unlinked_author(self):
        pr = dict(PR, commits=4)
        first = page(commit("b" * 40), commit("c" * 40, None), total=4, more=True)
        second = page(commit("d" * 40, "UNKNOWN_KEY", None), commit(), total=4)
        with patch.object(verify.subprocess, "check_output", return_value=json.dumps([first, second])) as api:
            self.assertEqual(verify.unverified(REPO, pr), [
                ("c" * 40, "contributor", "UNSIGNED"), ("d" * 40, "submitter", "UNKNOWN_KEY")])
        self.assertIn("--paginate", api.call_args.args[0])

    def test_missing_stale_or_incomplete_results_fail_closed(self):
        for responses in ([], [page()], [page(commit(), more=True)], [page(commit(), total=2)],
                          [page(commit(), head="b" * 40)], [page(commit("b" * 40))]):
            with self.subTest(responses=responses), patch.object(verify, "pages", return_value=responses):
                with self.assertRaises(ValueError):
                    verify.unverified(REPO, PR)

    def test_transient_error_is_not_a_signing_request(self):
        for state in ("GPGVERIFY_UNAVAILABLE", "GPGVERIFY_ERROR", "OCSP_PENDING", "OCSP_ERROR"):
            with patch.object(verify, "pages", return_value=[page(commit(state=state))]):
                with self.assertRaisesRegex(ValueError, "Retry"):
                    verify.unverified(REPO, PR)
        with patch.object(verify, "pages", side_effect=subprocess.CalledProcessError(1, "gh")):
            with self.assertRaises(subprocess.CalledProcessError):
                verify.unverified(REPO, PR)

    def run_event(self, event, state, *args, files=None, attempt=1):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "event.json"
            output = Path(directory) / "output"
            payload = {"workflow_run": RUN, "action": "requested"} if event == "workflow_run" else {"pull_request": PR}
            path.write_text(json.dumps(payload))
            responses = [[page(commit(state=state))], [files or [{"filename": "utils/build_runtime.py"}]]]
            with patch.dict(os.environ, GITHUB_REPOSITORY=REPO, GITHUB_EVENT_PATH=str(path), GITHUB_EVENT_NAME=event,
                            GITHUB_OUTPUT=str(output), GITHUB_RUN_ATTEMPT=str(attempt)), \
                    patch.object(sys, "argv", ["verify_commits.py", *args]), patch("builtins.print"), \
                    patch.object(verify, "get", side_effect=[PR, [{"name": "verified-commits.yml"}]]), \
                    patch.object(verify, "pages", side_effect=responses):
                verify.main()
            return output.read_text() if output.is_file() else ""

    def test_automatic_builds_only_for_runtime_inputs_or_tests(self):
        cases = {
            "build_darwin=true\nbuild_linux=true\n": ("utils/build_runtime.py", "utils/update_distributions.py",
                                                  "toolchain/export_runtime.py.tpl",
                                                  ".github/workflows/runtime.yml", "toolchain/distributions/hermetic_llvm.jsonc"),
            "build_darwin=false\nbuild_linux=true\n": ("toolchain/glibc_packages.json", "tests/runtime/musl.MODULE.bazel"),
            "build_darwin=true\nbuild_linux=false\n": ("tests/hermetic_llvm/cpp_part.cc", "tests/darwin_sdk_version_test.sh",
                                                   "tests/scripts/run_darwin_runtime_tests.sh", "toolchain/distributions/github.jsonc"),
            "build_darwin=false\nbuild_linux=false\n": ("toolchain/internal/configure.bzl", "README.md",
                                                    "toolchain/distributions/runtimes/23.1.8.json"),
        }
        for expected, names in cases.items():
            for name in names:
                with self.subTest(name=name):
                    self.assertEqual(self.run_event("pull_request", "VALID", "--runtime", files=[{"filename": name}]), expected)

    def test_musl_manifest_selects_linux_once_archives_are_pinned(self):
        with patch.object(verify, "pages", return_value=[[{"filename": "toolchain/musl.json"}]]), \
                patch.object(verify.subprocess, "check_output", return_value=b'{"musl_version":"1.2.6"}') as api:
            self.assertEqual(verify.runtime_targets(REPO, PR), set())
            self.assertIn(f"repos/{REPO}/contents/toolchain/musl.json?ref={HEAD}", api.call_args.args[0])
            api.return_value = b'{"archives":{"x86_64":{},"aarch64":{}}}'
            self.assertEqual(verify.runtime_targets(REPO, PR), {"linux"})

    def test_renames_pagination_and_truncated_diffs(self):
        first = [{"filename": "tests/runtime/test.cc"}]
        second = [{"filename": "other", "previous_filename": "tests/hermetic_llvm/test.cc"}]
        with patch.object(verify, "pages", return_value=[first, second]) as files:
            self.assertEqual(verify.runtime_targets(REPO, dict(PR, changed_files=2)), verify.ALL_TARGETS)
            files.return_value = [first]
            self.assertEqual(verify.runtime_targets(REPO, dict(PR, changed_files=2)), verify.ALL_TARGETS)
            self.assertEqual(verify.runtime_targets(REPO, PR), {"linux"})
        with patch.object(verify, "pages") as files:
            self.assertEqual(verify.runtime_targets(REPO, dict(PR, changed_files=3001)), verify.ALL_TARGETS)
            files.assert_not_called()

    def test_requested_reruns_still_require_signatures(self):
        self.assertEqual(self.run_event("pull_request", "VALID", "--runtime", files=[{"filename": "README.md"}], attempt=2),
                         "build_darwin=true\nbuild_linux=true\n")
        with self.assertRaisesRegex(SystemExit, "Sign"):
            self.run_event("pull_request", None, "--runtime", attempt=2)

    def test_gate_blocks_unsigned_and_invalid_commits_without_writing(self):
        with patch.object(verify, "review") as post:
            self.run_event("pull_request", "VALID")
            for state in (None, "BAD_EMAIL"):
                with self.assertRaisesRegex(SystemExit, "Sign"):
                    self.run_event("pull_request", state)
            with self.assertRaisesRegex(ValueError, "trusted"):
                self.run_event("pull_request", None, "--review")
            post.assert_not_called()

    def test_only_trusted_event_posts_for_an_unverified_head(self):
        with patch.object(verify, "review") as post:
            self.run_event("workflow_run", "VALID", "--review")
            post.assert_not_called()
            self.run_event("workflow_run", None, "--review")
            post.assert_called_once_with(REPO, PR, [(HEAD, "contributor", "UNSIGNED")])

    def test_once_per_pr_hint_only_for_skipped_production(self):
        with patch.object(verify, "review") as post:
            self.run_event("workflow_run", "VALID", "--review", files=[{"filename": "README.md"}])
            post.assert_called_once_with(REPO, PR, [])
        live = json.dumps(dict(PR, state="open"))
        with patch.object(verify.subprocess, "check_output", return_value=live), \
                patch.object(verify.subprocess, "run") as send, patch.object(verify, "pages", return_value=[[]]) as reviews:
            verify.review(REPO, PR, [])
            body = next(arg[5:] for arg in send.call_args.args[0] if arg.startswith("body="))
            self.assertIn("/build-runtimes", body)
            reviews.return_value = [[{"user": {"login": "github-actions[bot]"}, "commit_id": "c" * 40, "body": body}]]
            verify.review(REPO, PR, [])
            send.assert_called_once()

    def test_release_branch_requests_signatures_without_runtime_hint(self):
        with patch.dict(PR, base={"ref": "RELEASE_2_0", "sha": "b" * 40}), patch.object(verify, "review") as post:
            self.run_event("workflow_run", "VALID", "--review", files=[{"filename": "README.md"}])
            post.assert_not_called()
            self.run_event("workflow_run", None, "--review")
            post.assert_called_once_with(REPO, PR, [(HEAD, "contributor", "UNSIGNED")])

    def test_single_review_for_all_authors_and_no_duplicate_on_retry(self):
        failures = [(HEAD, "one", "UNSIGNED"), ("b" * 40, "two", "BAD_EMAIL"), ("c" * 40, "one", "UNSIGNED")]
        live = json.dumps(dict(PR, state="open"))
        with patch.object(verify.subprocess, "check_output", return_value=live), \
                patch.object(verify.subprocess, "run") as post, patch.object(verify, "pages", return_value=[[]]) as reviews:
            verify.review(REPO, PR, failures)
            args = post.call_args.args[0]
            self.assertIn("event=COMMENT", args)
            self.assertIn("commit_id=" + HEAD, args)
            body = next(arg[5:] for arg in args if arg.startswith("body="))
            self.assertEqual(body.count("@one"), 1)
            self.assertIn("@two", body)
            self.assertIn(verify.GUIDE, body)
            for sha, _, _ in failures:
                self.assertIn(sha[:12], body)
            reviews.return_value = [[], [{"user": {"login": "github-actions[bot]"}, "commit_id": HEAD, "body": body}]]
            verify.review(REPO, PR, failures)
            post.assert_called_once()

    def test_no_review_after_force_push_or_close(self):
        for current in (dict(PR, state="closed"), dict(PR, state="open", head={"sha": "b" * 40})):
            with patch.object(verify, "pages", return_value=[[]]), \
                    patch.object(verify.subprocess, "check_output", return_value=json.dumps(current)), \
                    patch.object(verify.subprocess, "run") as post:
                verify.review(REPO, PR, [(HEAD, "one", "UNSIGNED")])
                post.assert_not_called()
