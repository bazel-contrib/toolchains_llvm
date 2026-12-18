#!/usr/bin/env bash
set -euo pipefail
scripts_dir="${BASH_SOURCE[0]%/*}"
source "${scripts_dir}/bazel.sh"
cd "${scripts_dir}/.."
# LLVM <=21 deadlocks enumerating dyld images on current macOS.
"${bazel}" --bazelrc=/dev/null test "${common_test_args[@]}" \
  --repo_env=LLVM_VERSION=22.1.8 //:lsan_test
