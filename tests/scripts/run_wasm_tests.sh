#!/usr/bin/env bash
set -euo pipefail
scripts_dir="$(cd "${BASH_SOURCE[0]%/*}" && pwd)"
source "${scripts_dir}/bazel.sh"
cd "${scripts_dir}/.."
"${bazel}" ${TEST_MIGRATION:+"--strict"} --bazelrc=/dev/null test \
  "${common_test_args[@]}" --copt=-v --linkopt=-Wl,-t //wasm:all
