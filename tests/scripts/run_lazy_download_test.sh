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

scripts_dir="${BASH_SOURCE[0]%/*}"
# shellcheck source=tests/scripts/bazel.sh
source "${scripts_dir}/bazel.sh"
cd "${scripts_dir}/../lazy_download"

# Bazel loads every registered toolchain, including those for other execution
# platforms, so loading one must not download its LLVM distribution.
for repository in llvm_linux_aarch64 llvm_linux_x86_64; do
  "${bazel}" --bazelrc=/dev/null query "${common_args[@]}" --lockfile_mode=off "@${repository}//:all"
done
