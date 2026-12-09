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

# Checks that `target_system_name` sets the triple a toolchain compiles
# and links for, along with the libc it reports.
# Toolchains that don't set it are not affected.

set -euo pipefail

scripts_dir="$(dirname "${BASH_SOURCE[0]}")"
# shellcheck source=tests/scripts/bazel.sh
source "${scripts_dir}/bazel.sh"
cd "${scripts_dir}/../musl"
common_test_args+=(--repositories_without_autoloads=cc_compatibility_proxy)

# Check compilation and linking separately: a combined query could pass while
# only one action gets the target flag. Actual builds are in run_musl_tests.sh.
for mnemonic in CppCompile CppLink; do
  musl_actions="$("${bazel}" --bazelrc=/dev/null aquery \
    "mnemonic(\"${mnemonic}\", //:smoke)" \
    "${common_test_args[@]}" \
    --platforms=@toolchains_llvm//platforms:linux-x86_64 \
    --extra_toolchains=@llvm_musl//:cc-toolchain-x86_64-linux \
    --output=text)"
  grep -Fq -- '--target=x86_64-unknown-linux-musl' <<<"${musl_actions}"
  if [[ ${mnemonic} == CppCompile ]]; then
    grep -Fq -- 'include/x86_64-unknown-linux-musl/c++/v1' <<<"${musl_actions}"
  else
    grep -Eq -- '-L[^ ]*/lib/x86_64-unknown-linux-musl' <<<"${musl_actions}"
  fi
  if grep -Fq -- '--target=x86_64-unknown-linux-gnu' <<<"${musl_actions}"; then
    echo >&2 "The musl toolchain passed the gnu target triple"
    exit 1
  fi

  default_actions="$("${bazel}" --bazelrc=/dev/null aquery \
    "mnemonic(\"${mnemonic}\", //:smoke)" \
    "${common_test_args[@]}" \
    --platforms=@toolchains_llvm//platforms:linux-x86_64 \
    --extra_toolchains=@llvm_gnu//:cc-toolchain-x86_64-linux \
    --output=text)"
  grep -Fq -- '--target=x86_64-unknown-linux-gnu' <<<"${default_actions}"
  if grep -Fq -- 'linux-musl' <<<"${default_actions}"; then
    echo >&2 "The default toolchain used the musl target triple"
    exit 1
  fi
done

# The musl toolchain reports musl's libc and declares musl's libc++ include directory.
musl_toolchain_info="$("${bazel}" --bazelrc=/dev/null cquery \
  '@bazel_tools//tools/cpp:current_cc_toolchain' \
  "${common_test_args[@]}" \
  --platforms=@toolchains_llvm//platforms:linux-x86_64 \
  --extra_toolchains=@llvm_musl//:cc-toolchain-x86_64-linux \
  --output=starlark \
  --starlark:expr='[(p.libc, p.built_in_include_directories) for k, p in providers(target).items() if k.endswith("%CcToolchainInfo")]')"
grep -Fq -- '"musl"' <<<"${musl_toolchain_info}"
grep -Fq -- 'include/x86_64-unknown-linux-musl/c++/v1' <<<"${musl_toolchain_info}"

default_libc="$("${bazel}" --bazelrc=/dev/null cquery \
  '@bazel_tools//tools/cpp:current_cc_toolchain' \
  "${common_test_args[@]}" \
  --platforms=@toolchains_llvm//platforms:linux-x86_64 \
  --extra_toolchains=@llvm_gnu//:cc-toolchain-x86_64-linux \
  --output=starlark \
  --starlark:expr='[p.libc for k, p in providers(target).items() if k.endswith("%CcToolchainInfo")]')"
grep -Fq -- '"glibc"' <<<"${default_libc}"

echo "target_system_name tests passed"
