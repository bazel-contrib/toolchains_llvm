"""Check GitHub's signature verdict for each PR commit, excluding the synthetic merge."""

import argparse
import json
import os
from pathlib import Path
import subprocess


GUIDE = ("https://github.com/NHSDigital/software-engineering-quality-framework/"
         "blob/main/practices/guides/retrospective-commit-signing.md")
# Inputs to @llvm_toolchain//:export_runtime and the checks run on its output.
# Changes to consumer selection and the published pins use the regular test suite.
ALL_TARGETS = frozenset({"linux", "darwin"})
SHARED_INPUTS = {
    ".github/workflows/runtime.yml",
    "MODULE.bazel",
    "toolchain/export_runtime.py.tpl",
    "toolchain/runtime_export.bzl",
    "toolchain/distributions/hermetic_llvm.jsonc",
    "utils/BUILD.bazel",
    "utils/build_runtime.py",
    "utils/update_distributions.py",
}
LINUX_INPUTS = {
    "toolchain/glibc_packages.json",
    "tests/scripts/run_runtime_tests.sh",
}
DARWIN_INPUTS = {
    "toolchain/distributions/github.jsonc",
    "tests/darwin_sdk_version_test.sh",
    "tests/scripts/run_darwin_runtime_tests.sh",
}
QUERY = """
query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      headRefOid
      commits(first: 100, after: $endCursor) {
        totalCount
        pageInfo { hasNextPage endCursor }
        nodes { commit { oid author { user { login } } signature { isValid state } } }
      }
    }
  }
}
"""


def pages(endpoint, *args):
    return json.loads(subprocess.check_output(["gh", "api", "--paginate", "--slurp", endpoint, *args]))


def runtime_targets(repo, pr):
    # GitHub limits PR files to 3,000. Never skip a build on a truncated diff.
    count = pr["changed_files"]
    if count > 3000:
        return ALL_TARGETS
    files = pages(f"repos/{repo}/pulls/{pr['number']}/files?per_page=100")
    if sum(map(len, files)) != count:
        return ALL_TARGETS
    paths = {path for page in files for change in page
             for path in (change["filename"], change.get("previous_filename", ""))}
    if SHARED_INPUTS & paths:
        return ALL_TARGETS
    targets = set()
    if LINUX_INPUTS & paths or any(p.startswith("tests/runtime/") for p in paths):
        targets.add("linux")
    elif "toolchain/musl.json" in paths:
        # The sysroot workflow builds an unpinned candidate first. The LLVM
        # producer can consume it only once the manifest pins its archives.
        endpoint = f"repos/{repo}/contents/toolchain/musl.json?ref={pr['head']['sha']}"
        raw = subprocess.check_output(["gh", "api", endpoint, "-H", "Accept: application/vnd.github.raw+json"])
        if "archives" in json.loads(raw):
            targets.add("linux")
    if DARWIN_INPUTS & paths or any(p.startswith("tests/hermetic_llvm/") for p in paths):
        targets.add("darwin")
    return targets


def unverified(repo, pr):
    owner, name = repo.split("/")
    responses = pages("graphql", "-f", "query=" + QUERY, "-f", "owner=" + owner,
                      "-f", "name=" + name, "-F", "number=" + str(pr["number"]))
    head = pr["head"]["sha"]
    seen = set()
    failures = []
    complete = False
    for response in responses:
        current = response["data"]["repository"]["pullRequest"]
        if current["headRefOid"] != head:
            raise ValueError("PR head changed. Check the workflow for the new revision.")
        commits = current["commits"]
        if commits["totalCount"] != pr["commits"]:
            raise ValueError("PR commit count changed. Check the workflow for the new revision.")
        complete = not commits["pageInfo"]["hasNextPage"]
        for node in commits["nodes"]:
            commit = node["commit"]
            sha = commit["oid"]
            seen.add(sha)
            signature = commit["signature"]
            if signature and signature["isValid"] is True:
                continue
            state = signature["state"] if signature else "UNSIGNED"
            if state in ("GPGVERIFY_UNAVAILABLE", "GPGVERIFY_ERROR", "OCSP_PENDING", "OCSP_ERROR"):
                raise ValueError(f"GitHub verification unavailable for {sha} ({state}). Retry the check.")
            user = (commit["author"] or {}).get("user") or pr["user"]
            failures.append((sha, user["login"], state))

    if not complete or head not in seen or len(seen) != pr["commits"]:
        raise ValueError("Incomplete PR commit list. Cannot verify this revision.")
    return failures


def signing_request(failures):
    authors = ", ".join("@" + login for login in sorted({login for _, login, _ in failures}))
    details = "\n".join(f"- `{sha[:12]}` ({state.lower()})" for sha, _, state in failures)
    return (
        f"{authors}, please sign your commits so GitHub can verify them and CI can run. "
        f"You can [sign existing commits retroactively]({GUIDE}). "
        "If you already signed a commit, check its verification details on GitHub.\n\n"
        f"GitHub could not verify the following commits.\n\n{details}\n\n"
        "CI will check again when you push the updated commits."
    )


def review(repo, pr, failures):
    """Request signatures once per head, or suggest optional builds once per PR."""
    endpoint = f"repos/{repo}/pulls/{pr['number']}"
    head = pr["head"]["sha"]
    marker = "<!-- toolchains_llvm:verified-commits -->" if failures else "<!-- toolchains_llvm:optional-runtimes -->"
    for page in pages(endpoint + "/reviews?per_page=100"):
        for item in page:
            if ((item.get("user") or {}).get("login") == "github-actions[bot]" and (not failures or item["commit_id"] == head)
                    and marker in (item["body"] or "")):
                return

    # Avoid sending stale feedback after a force-push or a closed PR.
    current = json.loads(subprocess.check_output(["gh", "api", endpoint]))
    if current["state"] != "open" or current["head"]["sha"] != head:
        return
    body = signing_request(failures) if failures else (
        "CI builds only the runtime packages affected by these changes. To build and test all Linux and Darwin "
        "archives, a maintainer with write access can post `/build-runtimes` as a new PR comment "
        "after the LLVM runtimes check finishes. The run uploads artifacts for 14 days without publishing them."
    )
    body += "\n\n" + marker
    subprocess.run(["gh", "api", endpoint + "/reviews", "--method", "POST", "--silent",
                    "-f", "event=COMMENT", "-f", "commit_id=" + head, "-f", "body=" + body], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--review", action="store_true")
    modes.add_argument("--runtime", action="store_true")
    args = parser.parse_args()
    if args.review and os.environ["GITHUB_EVENT_NAME"] != "pull_request_target":
        raise ValueError("Reviewing requires the trusted base workflow")
    repo = os.environ["GITHUB_REPOSITORY"]
    pr = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())["pull_request"]
    failures = unverified(repo, pr)
    if args.review:
        if failures or (pr["base"]["ref"] == "master" and runtime_targets(repo, pr) != ALL_TARGETS):
            review(repo, pr, failures)
        return
    if not failures:
        print(f"GitHub verified {pr['commits']} of {pr['commits']} PR commits.")
        if args.runtime:
            # A maintainer can explicitly re-run this workflow through the UI or PR command.
            targets = ALL_TARGETS if int(os.environ["GITHUB_RUN_ATTEMPT"]) > 1 else runtime_targets(repo, pr)
            print("Selected runtime targets:", ", ".join(sorted(targets)) or "none")
            with Path(os.environ["GITHUB_OUTPUT"]).open("a") as output:
                for target in sorted(ALL_TARGETS):
                    output.write(f"build_{target}={str(target in targets).lower()}\n")
        return
    for sha, login, state in failures:
        print(f"::error::GitHub could not verify {sha} by @{login} ({state}).")
    raise SystemExit("Sign the affected commits and push again. See " + GUIDE)


if __name__ == "__main__":
    main()
