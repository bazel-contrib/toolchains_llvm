import unittest
from unittest.mock import patch

import request_runtimes as runtime


REPO = "example/tools"
SHA = "a" * 40
EVENT = {"issue": {"number": 12, "pull_request": {"url": "example"}},
         "comment": {"body": "/build-runtimes", "user": {"login": "maintainer"}}}
PR = {"state": "open", "base": {"ref": "master"}, "head": {"repo": {"id": 15}, "sha": SHA, "ref": "feature"}}
RUN = {"id": 21, "display_title": "LLVM runtimes for PR #12", "head_sha": SHA, "head_branch": "feature",
       "head_repository": {"id": 15}, "pull_requests": [], "conclusion": "success", "run_attempt": 1,
       "html_url": "https://github.com/example/tools/actions/runs/21"}
LINUX = {"name": "Build x86_64 glibc-2.28 base", "conclusion": "success"}
DARWIN = {"name": "Verify Darwin arm64 compiler-rt and libLTO", "conclusion": "success"}


class RequestTest(unittest.TestCase):
    def setUp(self):
        send = patch.object(runtime.subprocess, "run")
        self.send = send.start()
        self.addCleanup(send.stop)

    def test_only_exact_pr_command(self):
        with patch.object(runtime, "get") as api:
            runtime.request(REPO, dict(EVENT, issue={"number": 12}))
            runtime.request(REPO, dict(EVENT, comment={"body": "/build-runtimes extra"}))
            api.assert_not_called()
        self.send.assert_not_called()

    def test_permission_checked_for_comment_author(self):
        for role in ("read", "triage", "none"):
            with patch.object(runtime, "get", return_value={"permission": role}) as api:
                runtime.request(REPO, EVENT)
                api.assert_called_once_with("repos/example/tools/collaborators/maintainer/permission")
        self.send.assert_not_called()

    def test_closed_wrong_base_or_deleted_fork(self):
        for pr in (dict(PR, state="closed"), dict(PR, base={"ref": "other"}), dict(PR, head={"repo": None})):
            with patch.object(runtime, "get", side_effect=[{"permission": "write"}, pr]):
                runtime.request(REPO, EVENT)
        self.send.assert_not_called()

    def test_wrong_fork_branch_pr_or_revision_and_incomplete_runs(self):
        for run in (dict(RUN, head_repository={"id": 99}), dict(RUN, head_repository=None),
                    dict(RUN, head_branch="other"), dict(RUN, display_title="LLVM runtimes for PR #11"),
                    dict(RUN, head_sha="b" * 40), dict(RUN, conclusion="failure"), dict(RUN, conclusion=None)):
            with self.subTest(run=run), patch.object(runtime, "get", side_effect=[
                {"permission": "admin"}, PR, {"workflow_runs": [run]}
            ]), self.assertRaises(SystemExit):
                runtime.request(REPO, EVENT)
        self.send.assert_not_called()

    def check_run(self, jobs, attempt=1, current=PR):
        responses = [{"permission": "write"}, PR, {"workflow_runs": [dict(RUN, run_attempt=attempt)]},
                     {"jobs": jobs}, current]
        with patch.object(runtime, "get", side_effect=responses) as api:
            runtime.request(REPO, EVENT)
            self.assertEqual(api.call_args_list[2].args[0],
                             f"repos/{REPO}/actions/workflows/runtime.yml/runs?event=pull_request&head_sha={SHA}")
            self.assertEqual(api.call_args_list[3].args[0],
                             f"repos/{REPO}/actions/runs/21/jobs?filter=latest&per_page=100")

    def test_fork_and_partial_reruns_still_request_missing_platform(self):
        for attempt, jobs in ((1, []), (2, [LINUX, dict(DARWIN, conclusion="skipped")]),
                              (3, [DARWIN, {"name": "build", "conclusion": "skipped"}])):
            with self.subTest(attempt=attempt):
                self.send.reset_mock()
                self.check_run(jobs, attempt)
                self.send.assert_called_once_with(
                    ["gh", "api", "--method", "POST", "repos/example/tools/actions/runs/21/rerun"], check=True)

    def test_full_build_is_not_repeated_even_on_first_attempt(self):
        for attempt in (1, 2):
            self.check_run([LINUX, DARWIN, {"name": "publish", "conclusion": "skipped"}], attempt)
        self.send.assert_not_called()

    def test_new_push_close_or_retarget_while_checking_jobs(self):
        for current in (dict(PR, head={"sha": "b" * 40}), dict(PR, state="closed"), dict(PR, base={"ref": "other"})):
            self.check_run([LINUX], current=current)
        self.send.assert_not_called()
