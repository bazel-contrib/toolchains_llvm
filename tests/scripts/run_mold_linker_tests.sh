#!/bin/bash
# Copyright 2026 The Bazel Authors.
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

system_name="$(uname -s)"
machine="$(uname -m)"
scripts_dir="$(cd "${BASH_SOURCE[0]%/*}" && pwd)"
source "${scripts_dir}/bazel.sh"
"${bazel}" version
# These are independent named CI scenarios. One failing must not skip the
# other, nor retain two copies of the full compiler archive simultaneously.
fixture="${1:-mold_module}"
case "${fixture}" in
mold_module | mold_manual) ;;
*)
  echo >&2 "Expected mold_module or mold_manual"
  exit 1
  ;;
esac
if [[ ${system_name}-${machine} == "Darwin-arm64" && ${fixture} == mold_manual ]]; then
  cd "${scripts_dir}/.."
  # Verify the Mach-O driver actually linked the runnable C++ test.
  log="$(mktemp)"
  trap 'rm -f "${log}"' EXIT
  "${bazel}" --bazelrc=/dev/null test "${common_test_args[@]}" \
    --extra_toolchains=@llvm_toolchain_mold//:cc-toolchain-aarch64-darwin \
    --linkopt=-Wl,-v //:stdlib_test 2>&1 | tee "${log}"
  grep -F 'mold-macho ' "${log}"
  exit 0
elif [[ ${system_name}-${machine} != "Linux-x86_64" ]]; then
  echo "Unsupported mold fixture: ${fixture} on ${system_name}-${machine}" >&2
  exit 1
fi
if [[ ${fixture} == mold_manual ]]; then
  # Port the full former WORKSPACE test, not merely an empty link smoke test.
  # tests/MODULE.bazel deliberately has no mold dependency or inject_repo.
  "${scripts_dir}/run_tests.sh" -O -T -W -t @llvm_toolchain_mold//:cc-toolchain-x86_64-linux
  cd "${scripts_dir}/.."
  target=//:stdlib_bin
else
  cd "${scripts_dir}/../mold_module"
  "${bazel}" --bazelrc=/dev/null test \
    "${common_test_args[@]}" \
    --extra_toolchains=@llvm_toolchain_mold//:cc-toolchain-x86_64-linux \
    --linkopt=-Wl,-v \
    //:mold_test
  target=//:mold_test
fi
binary="$("${bazel}" --bazelrc=/dev/null cquery "${common_args[@]}" \
  --extra_toolchains=@llvm_toolchain_mold//:cc-toolchain-x86_64-linux \
  --output=files "${target}")"
execution_root="$("${bazel}" --bazelrc=/dev/null info "${common_args[@]}" execution_root)"
readelf -p .comment "${execution_root}/${binary}" | grep -E 'mold [0-9]'
