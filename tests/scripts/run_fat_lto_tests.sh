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
cd "${scripts_dir}/../fat_lto"
scratch="$(mktemp -d)"
trap 'rm -rf "${scratch}"' EXIT
bin="${scratch}/bin"

test_args=(
  "${bazel}" --bazelrc=/dev/null test "${common_test_args[@]}"
  --lockfile_mode=off --repositories_without_autoloads=cc_compatibility_proxy
  --symlink_prefix="${scratch}/" -c opt --strip=never
)
bazel_test=("${test_args[@]}" --extra_toolchains=@tc//:all)

# Keep symbols so we can distinguish cross-file inlining from native linking.
run_targets() {
  "${bazel_test[@]}" "$@" //:guarded //:plain //:marker_only //:release //:shared
  "${bin}/plain"
  "${bin}/marker_only"
  "${bin}/release"
  python3 - "${bin}/libshared.so" <<'PY'
import ctypes
import sys

assert ctypes.CDLL(sys.argv[1]).exported_answer() == 42
PY
}

check_symbol() {
  local binary="$1" expected="$2" actual=absent
  nm "${bin}/${binary}" >"${scratch}/symbols"
  if grep -qw fat_lto_answer "${scratch}/symbols"; then
    actual=present
  fi
  if [[ ${actual} != "${expected}" ]]; then
    echo >&2 "${binary}: fat_lto_answer is ${actual}, expected ${expected}"
    exit 1
  fi
}

check_linker() {
  readelf -p .comment "${bin}/$1" | grep -F "$2"
}

check_selective_links() {
  local release_linker="$1"
  # Each shared dependency must carry real machine code and bitcode.
  for obj in "${bin}"/_objs/common/answer{,.pic}.o; do
    readelf -SW "${obj}" | grep -F .llvm.lto
    nm "${obj}" | grep -w fat_lto_answer
  done
  check_symbol guarded present
  check_symbol plain present
  check_symbol marker_only present
  for binary in release libshared.so; do
    check_symbol "${binary}" absent
    check_linker "${binary}" "${release_linker}"
  done
}

# A marker alone is inert. No FatLTO objects or mold are needed by default.
run_targets
check_symbol release present
readelf -SW "${bin}"/_objs/common/answer.o >"${scratch}/sections"
if grep -F .llvm.lto "${scratch}/sections"; then
  echo >&2 "Unexpected FatLTO section in a default build"
  exit 1
fi

# An unusable mold pin must not fetch or affect LLD-only builds.
old_mold=--repo_env=TEST_MOLD_VERSION=3.0.0
run_targets --features=fat_lto_objects "${old_mold}" --nostart_end_lib //:native_actions
check_selective_links 'Linker: LLD'
for archive in common program; do
  readelf -SW "${bin}/lib${archive}.a" | grep -F .llvm.lto
done
check_linker guarded 'Linker: LLD'

features=(--features=fat_lto_objects --features=test_link_mold)
if "${bazel_test[@]}" "${features[@]}" "${old_mold}" //:guarded >"${scratch}/old.log" 2>&1; then
  echo >&2 "Unexpectedly accepted a mold version without FatLTO support"
  exit 1
fi
grep -F 'mold 3.0.0 is too old' "${scratch}/old.log"

# Native test links are independently selectable without compiling bitcode.
"${bazel_test[@]}" --features=test_link_mold //:guarded
check_linker guarded 'mold 3.'
check_symbol guarded present

run_targets "${features[@]}"
check_selective_links 'Linker: LLD'
check_linker guarded 'mold 3.'
check_linker plain 'Linker: LLD'

# The separate layout feature belongs on LLD final links only.
check_layout() {
  local binary="$1" expected="$2"
  local result=absent
  test -s "${bin}/${binary}-0.params"
  if grep -Fq -- 'keep-text-section-prefix' "${bin}/${binary}-0.params"; then
    result=present
  fi
  [[ ${result} == "${expected}" ]] || {
    echo >&2 "Unexpected text layout on ${binary}"
    exit 1
  }
}
check_layout guarded absent
check_layout plain absent
check_layout marker_only present
check_layout release present
check_layout libshared.so present

# Bazel retains control of indexing, backend actions and the final link.
"${bazel_test[@]}" "${features[@]}" --features=thin_lto //:guarded //:release
check_linker guarded 'Linker: LLD'

# Use the system toolchain alone. The minimal distribution rejects sanitizers.
bazel_test=("${test_args[@]}" --extra_toolchains=@gold//:all)
"${bazel_test[@]}" --features=fat_lto_objects --features=asan \
  --repo_env=RELEASE_MOLD_VERSION=3.0.0 //:native_actions_asan_test

# The release plugin and test linker have independent catalogue pins.
"${bazel_test[@]}" --features=test_link_mold \
  --repo_env=RELEASE_MOLD_VERSION=3.0.0 //:guarded
check_linker guarded 'mold 3.'
check_symbol guarded present

run_targets --features=fat_lto_objects "${old_mold}"
check_selective_links 'mold 3.'

run_targets "${features[@]}" //:native_actions
check_selective_links 'mold 3.'
check_linker guarded 'mold 3.'
check_layout release absent
check_layout libshared.so absent
