"""Handle a maintainer's /build-runtimes comment without checking out PR code."""

import json
import os
from pathlib import Path
import subprocess


def get(endpoint):
    return json.loads(subprocess.check_output(["gh", "api", endpoint]))


def both_platforms_built(run_url):
    # A partial retry can succeed with an entire platform still skipped.
    # The latest jobs include the successful results retained from earlier attempts.
    jobs = get(f"{run_url}/jobs?filter=latest&per_page=100")["jobs"]
    linux = [j for j in jobs if j["name"].startswith("Build ")]
    darwin = [j for j in jobs if j["name"] == "Verify Darwin arm64 compiler-rt and libLTO"]
    return bool(linux and darwin) and all(j["conclusion"] == "success" for j in linux + darwin)


def request(repo, event):
    if not event["issue"].get("pull_request") or event["comment"]["body"] != "/build-runtimes":
        return
    actor = event["comment"]["user"]["login"]
    root = f"repos/{repo}"
    # author_association alone cannot distinguish read-only collaborators.
    if get(f"{root}/collaborators/{actor}/permission")["permission"] not in ("write", "maintain", "admin"):
        print("Only maintainers with write access can request a runtime build.")
        return
    number = event["issue"]["number"]
    pr = get(f"{root}/pulls/{number}")
    if pr["state"] != "open" or pr["base"]["ref"] != "master" or not pr["head"]["repo"]:
        return
    head = pr["head"]
    # Fork runs can have an empty pull_requests array. Match the PR number in
    # the run name as well as the exact fork, branch and head commit.
    runs = get(f"{root}/actions/workflows/runtime.yml/runs?event=pull_request&head_sha={head['sha']}")
    run = next((r for r in runs["workflow_runs"]
                if r["display_title"] == f"LLVM runtimes for PR #{number}"
                and r["head_sha"] == head["sha"] and r["head_branch"] == head["ref"]
                and (r["head_repository"] or {}).get("id") == head["repo"]["id"]), None)
    if not run or run["conclusion"] != "success":
        raise SystemExit("Wait for runtime commit verification to pass on the current PR revision.")
    print(run["html_url"])
    run_url = f"{root}/actions/runs/{run['id']}"
    if both_platforms_built(run_url):
        print("Both runtime platforms have already been built.")
        return
    current = get(f"{root}/pulls/{number}")
    if current["state"] != "open" or current["base"]["ref"] != "master" or current["head"]["sha"] != head["sha"]:
        print("PR changed while selecting the runtime run.")
        return
    subprocess.run(["gh", "api", "--method", "POST", f"{run_url}/rerun"], check=True)


if __name__ == "__main__":
    if os.environ["GITHUB_EVENT_NAME"] != "issue_comment":
        raise SystemExit("Expected a PR comment on the default branch.")
    request(os.environ["GITHUB_REPOSITORY"], json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text()))
