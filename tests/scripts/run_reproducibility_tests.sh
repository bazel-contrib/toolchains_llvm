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
# Use two batch builds, including for manual runs outside the CI driver.
BAZEL_BATCH=1
# shellcheck source=tests/scripts/bazel.sh
source "${scripts_dir}/bazel.sh"
cd "${scripts_dir}/../hermetic_llvm"

work="$(mktemp -d "${TEST_BAZEL_OUTPUT_ROOT:-${TMPDIR:-/tmp}}/llvm-repro.XXXXXXXX")"
# In CI, run_ci.py owns the output tree and waits for all descendants
# before removing it. Only standalone runs need their own cleanup.
if [[ -z ${TEST_BAZEL_OUTPUT_ROOT:-} ]]; then
  trap 'rm -rf "${work}"' EXIT
fi

for attempt in first second; do
  # Only downloads may be reused. Separate output bases and disabled action
  # caches force a fresh compilation, archive and link on each pass.
  # Request the libraries explicitly. With --start-lib, Linux can link
  # stdlib_test directly from objects without creating either archive.
  "${bazel}" --output_base="${work}/${attempt}" --bazelrc=/dev/null test \
    "${common_test_args[@]}" --lockfile_mode=off \
    --repo_env=LLVM_VERSION=23.1.6.2 --disk_cache= --remote_cache= \
    --symlink_prefix="${work}/${attempt}-" //:c_part //:cpp_part //:stdlib_test
done

for artifact in libc_part.a libcpp_part.a stdlib_test; do
  echo "Comparing ${artifact} from independent builds"
  cmp "${work}/first-bin/${artifact}" "${work}/second-bin/${artifact}"
done
