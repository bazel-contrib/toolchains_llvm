#!/bin/bash
# Copyright 2018 The Bazel Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

set -euo pipefail

toolchain_name=""
enable_omp_targets="1"
enable_wasm_tests="1"
enable_linker_trace="1"
LLVM_VERSION=""

while getopts "hOTt:v:W" opt; do
  case "${opt}" in
  "h")
    echo "Usage:"
    echo "-t - Toolchain name to use for testing; default is llvm_toolchain"
    exit 2
    ;;
  "O")
    enable_omp_targets=""
    ;;
  "T")
    enable_linker_trace=""
    ;;
  "t")
    toolchain_name="${OPTARG}"
    ;;
  "v")
    LLVM_VERSION="${OPTARG}"
    ;;
  "W")
    enable_wasm_tests=""
    ;;
  *)
    echo "invalid option: -${OPTARG}"
    exit 1
    ;;
  esac
done

scripts_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${scripts_dir}/bazel.sh"
# Do not start an idle server in the root workspace just to print the version:
# its repo-cache garbage collection can race with the tests workspace's cleanup.
"${bazel}" --version

cd "${scripts_dir}"

set -x
test_args=(
  "--extra_toolchains=${toolchain_name}"
  "--copt=-v"
  "--linkopt=-Wl,-v"
)
if [[ -n "${enable_linker_trace}" ]]; then
  test_args+=("--linkopt=-Wl,-t")
fi

targets=(
  "//:all"
)
# :test_cxx_standard_is_20 builds with a version of the default toolchain, if
# we're trying to build with a different toolchain then it's likely the default
# toolchain won't work so :test_cxx_standard_is_20 won't build.
if [[ -z "${toolchain_name}" ]]; then
  targets+=("//:test_cxx_standard_is_20")
  # :conly_flags_test checks conly_flags that only @llvm_toolchain sets.
  targets+=("//:conly_flags_test")
  # :extra_files_compile_test depends on extra_compiler_files on @llvm_toolchain;
  # restricted to linux because the cc_test target uses linux-only constraints.
  if [[ ${OSTYPE} == 'linux'* ]]; then
    targets+=("//:extra_files_compile_test")
    # Runtime sanitizer tests. Tagged `manual` (so they stay out of `//:all`)
    # and listed here only for the default toolchain: they require a sanitizer
    # runtime new enough for the host glibc, which the pinned LLVM 13.0.0
    # toolchain used by the container tests is not.
    targets+=("//:asan_test" "//:lsan_test" "//:ubsan_test" "//:tsan_test" "//:asan_ubsan_test")
  fi
fi

if [[ -n "${enable_omp_targets}" ]]; then
  targets+=("//:omp_tests")
fi

if [[ -n "${LLVM_VERSION}" ]]; then
  echo "LLVM_VERSION=${LLVM_VERSION}"
  common_test_args+=(
    "--repo_env=LLVM_VERSION=${LLVM_VERSION}"
  )
fi

"${bazel}" ${TEST_MIGRATION:+"--strict"} --bazelrc=/dev/null test \
  "${common_test_args[@]}" "${test_args[@]}" "${targets[@]}"

# Note that the following flags are currently known to cause issues in migration tests:
# --incompatible_disallow_struct_provider_syntax # https://github.com/bazelbuild/bazel/issues/7347
# --incompatible_no_rule_outputs_param # from rules_rust

# CI runs Wasm as a named scenario with its own task-owned output/cache root.
# Do not erase the user's global repository cache to make room for another LLVM.
if [[ -z "${toolchain_name}" ]] && [[ -n "${enable_wasm_tests}" ]]; then
  "${scripts_dir}/run_wasm_tests.sh"
fi

# Check the custom rule API on the pinned Darwin and current Unix configs.
if [[ -z ${toolchain_name} ]]; then
  "${bazel}" --bazelrc=/dev/null build "${common_test_args[@]}" "${test_args[@]}" \
    --collect_code_coverage --instrumentation_filter='^//coverage:included$' \
    //coverage:included //coverage:excluded
fi
