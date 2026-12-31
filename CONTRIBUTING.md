# Contributing to toolchains_llvm

Start from `master`. For a bug, include the host and target OS and architecture,
Bazel and LLVM versions, the relevant `MODULE.bazel` tags and a small failing
command. A regression test that fails before your change helps reviewers
verify the fix.

## Sign every commit

CI checks every commit in a pull request before running lint, tests or
runtime builds. [Set up commit signing](https://docs.github.com/en/authentication/managing-commit-signature-verification/signing-commits)
and check that GitHub marks each commit as verified. If you have already
pushed unsigned commits, follow the [retrospective signing guide](https://github.com/NHSDigital/software-engineering-quality-framework/blob/main/practices/guides/retrospective-commit-signing.md).
Rewriting history changes commit IDs. Coordinate with other contributors
before updating a shared branch. CI checks the updated commits automatically.

## Request runtime builds

For PRs targeting `master`, the [LLVM runtimes workflow](.github/workflows/runtime.yml)
checks commit signatures. Changes to the shared producer build both platforms.
Platform-specific inputs and tests trigger only the affected builds. For
example, a Darwin test change builds one archive and skips all 22 Linux
packages. Other changes skip production. If any builds are skipped, CI
leaves one review on the PR explaining how to request them.

After the LLVM runtimes workflow succeeds, a maintainer with write access can
post `/build-runtimes` as a new comment in the PR conversation. This reruns
the LLVM runtimes workflow for the current revision. You can also select
**Re-run all jobs** on that workflow. Each new push gets a fresh decision.
Both methods use GitHub's [30-day rerun window](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/re-run-workflows-and-jobs)
from the initial run. If the window has closed, push a new signed commit and
request the full matrix once the new workflow run succeeds.

The full run builds and tests 22 Linux packages and one Darwin package.
[Download the artifacts](docs/distribution-catalogues.md#verify-and-publish)
within 14 days. PR runs cannot publish a release.

## Choose a local check

Run these commands from the repository root. Use Python 3.9 or newer for the
script tests and CI scenarios. Use Bazel 8 or 9 for the Starlark tests.
Bazelisk can select a version with `USE_BAZEL_VERSION`. Bazel may download
dependencies on the first run.

- For changes to repository rules, selection logic or catalogue data, run
  `bazel test --check_direct_dependencies=off //toolchain/...`.
- For distribution scripts, run
  `python3 -m unittest discover -s utils -p '*_test.py'`.
- For compiler wrappers, run
  `python3 -m unittest discover -s tests -p '*_wrapper_test.py'`.
- For CI or README examples, run
  `python3 -m unittest discover -s tests/scripts -p '*_test.py'`.

The root module tests the toolchain implementation. The separate
[`tests` module](tests/MODULE.bazel) consumes the local checkout. To test an
actual compilation, choose a scenario for your host from the
[CI guide](docs/ci-coverage.md). List the commands without downloads first.

```sh
python3 tests/scripts/run_ci.py linux quick --list
python3 tests/scripts/run_ci.py macos compatibility --list
```

For example, run just the wrapper tests on Linux or macOS with the matching
command below. Replace `tool-wrappers` with another name from the list, or omit
`--scenario tool-wrappers` to run the entire group.

```sh
python3 tests/scripts/run_ci.py linux quick --scenario tool-wrappers
python3 tests/scripts/run_ci.py macos compatibility --scenario tool-wrappers
```

The driver prints a results directory containing logs and `results.json`.
Compiler scenarios download Bazelisk, Bazel and toolchains and can require
several gigabytes of disk. Check the [workflow](.github/workflows/tests.yml)
for platform prerequisites such as Xcode on macOS or QEMU for Linux cross
tests. Leave disposable runner setup to CI.

## Submit a pull request

Explain the behavior change, link the issue, and list the checks you ran and
the platforms you could test. CI runs additional platforms and checks formatting
with [Trunk](.trunk/trunk.yaml). Address review threads before merging.

[Code owners](.github/CODEOWNERS) are the review contacts for this repository.
The [Bazel Central Registry metadata](https://github.com/bazelbuild/bazel-central-registry/blob/main/modules/toolchains_llvm/metadata.json)
lists maintainers for the published module.

## Release names

Use `vMAJOR.MINOR.PATCH` as the tag and title for toolchains_llvm releases.
Put highlights in the notes. Reserve a short title suffix after an em dash
for exceptional announcements and always keep the version first.

Publish Linux runtimes separately. Use `llvm-runtimes-<LLVM version>-YYYYMMDD`
for a new batch and `LLVM <version> Linux runtimes (YYYY-MM-DD)` as the
display name. Include the target C library version in every filename. See the
[runtime publication guide](docs/distribution-catalogues.md#verify-and-publish)
for the contents table, verification and recovery procedure.
