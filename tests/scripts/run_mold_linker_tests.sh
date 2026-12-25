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

run_mold_test() {
  "${bazel}" --bazelrc=/dev/null test "${common_test_args[@]}" \
    --extra_toolchains="${toolchain}" --linkopt=-Wl,-v "${target}"
}

# These are independent named CI scenarios. One failing must not skip the
# other, nor retain two copies of the full compiler archive simultaneously.
fixture="${1:-mold_module}"
case "${system_name}-${machine}-${fixture}" in
Darwin-arm64-mold_manual)
  toolchain=@llvm_toolchain_mold//:cc-toolchain-aarch64-darwin
  cd "${scripts_dir}/.."
  target=//:stdlib_test
  run_mold_test
  ;;
Linux-x86_64-mold_manual)
  toolchain=@llvm_toolchain_mold//:cc-toolchain-x86_64-linux
  # The manual Linux fixture covers the full suite without a mold module dependency.
  "${scripts_dir}/run_tests.sh" -O -T -W -t "${toolchain}"
  cd "${scripts_dir}/.."
  target=//:stdlib_bin
  ;;
Linux-x86_64-mold_module)
  toolchain=@llvm_toolchain_mold//:cc-toolchain-x86_64-linux
  cd "${scripts_dir}/../mold_module"
  target=//:mold_test
  run_mold_test
  ;;
*)
  echo "Unsupported mold fixture: ${fixture} on ${system_name}-${machine}" >&2
  exit 1
  ;;
esac

binary="$("${bazel}" --bazelrc=/dev/null cquery "${common_args[@]}" \
  --extra_toolchains="${toolchain}" \
  --output=files "${target}")"
execution_root="$("${bazel}" --bazelrc=/dev/null info "${common_args[@]}" execution_root)"
if [[ ${system_name} == Darwin ]]; then
  # mold stamps LC_BUILD_VERSION with tool 54321, even on a cached link.
  # https://github.com/rui314/mold/blob/v3.1.0/macho/chunks/mod.rs#L613-L618
  otool -l "${execution_root}/${binary}" | grep -E '^[[:space:]]*tool 54321$'
else
  readelf -p .comment "${execution_root}/${binary}" | grep -E 'mold [0-9]'
fi
