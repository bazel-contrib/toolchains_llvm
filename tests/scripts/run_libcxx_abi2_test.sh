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

scripts_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/scripts/bazel.sh
source "${scripts_dir}/bazel.sh"
root="$(cd "${scripts_dir}/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
cp "${root}/tests/libcxx_abi2/"{BUILD.bazel,MODULE.bazel,abi2_test.cc} "${work}/"
cd "${work}"
common_args+=("--override_module=toolchains_llvm=${root}")
# Resolve just the compiler before materializing its target runtime.
location="$("${bazel}" query "${common_args[@]}" --output=location @llvm_abi2_llvm//:BUILD.bazel)"
llvm="$(dirname "${location%%:*}")"
"${root}/utils/build_libcxx_abi2.sh" "${llvm}" "${work}/runtime.tar.gz"
mkdir runtime
tar -xzf runtime.tar.gz -C runtime
"${bazel}" test "${common_args[@]}" --spawn_strategy=sandboxed --test_output=all //:abi2_test
