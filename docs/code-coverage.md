# C++ code coverage with LLVM

These examples use the [Quickstart](../README.md#quickstart) toolchain and
Bazel 9.3.2 with LLVM 23.1.5. Run them from the workspace root. The example
target `//:check` is a single, unsharded `cc_test` linked with a `cc_library`
in the root package. Adjust the target, filter and output paths together for
your own project.

## Choose the code to measure

The [Bazel instrumentation filter](https://bazel.build/configure/coverage)
matches the labels of the libraries you want to measure. Here `^//:` selects
the root package. Use a filter such as `^//src[/:]` for `//src` and its
subpackages. Add `--instrument_test_targets` to measure test sources too.
This filter controls coverage selection. A custom rule that extracts compiler
flags directly from the toolchain may still see coverage flags.

The toolchain already supplies the instrumentation and link flags. Both
examples set the compilation directory recorded in the coverage map to
`/proc/self/cwd`. Bazel's LLVM LCOV collector strips that prefix, leaving
workspace-relative filenames even when compilation ran in a sandbox. This is
a path in the coverage data. It does not have to exist on macOS.

## Combined LCOV report

```sh
bazel coverage //:check \
  --instrumentation_filter='^//:' \
  --experimental_use_llvm_covmap \
  --action_env=BAZEL_USE_LLVM_NATIVE_COVERAGE=1 \
  --copt=-fcoverage-compilation-dir=/proc/self/cwd \
  --experimental_generate_llvm_lcov \
  --combined_report=lcov
grep '^DA:' bazel-out/_coverage/_coverage_report.dat
```

The `DA:` records give line numbers and execution counts. A passing test and
a file containing only source names and zero line totals can indicate that
the recorded source paths did not match the coverage manifest. Check the
filter and the paths before trusting a zero result.

## HTML and branch counts from llvm-cov

For a single C++ test, request LLVM profile data. The per-test file still
has the name `coverage.dat`. With LLVM LCOV generation disabled it contains
an indexed profile that `llvm-cov show` can read alongside the matching
instrumented binary.

```sh
bazel coverage //:check \
  --instrumentation_filter='^//:' \
  --experimental_use_llvm_covmap \
  --action_env=BAZEL_USE_LLVM_NATIVE_COVERAGE=1 \
  --copt=-fcoverage-compilation-dir=/proc/self/cwd \
  --noexperimental_generate_llvm_lcov

bazel run @llvm_toolchain//:llvm-cov -- show "$PWD/bazel-bin/check" \
  -instr-profile="$PWD/bazel-testlogs/check/coverage.dat" \
  -path-equivalence="/proc/self/cwd,$PWD" \
  -format=html -show-branches=count -output-dir="$PWD/coverage-html"
```

Open `coverage-html/index.html` and select a source file to see branch counts.
The path mapping lets LLVM locate the sources in your checkout. Run this before
rebuilding the test with different options. For dynamically loaded code, add
`-object` for each additional instrumented library. Use the combined LCOV
workflow above to aggregate multiple tests.
