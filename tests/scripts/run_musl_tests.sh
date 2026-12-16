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
cd "${scripts_dir}/../musl"

common_args+=(--repositories_without_autoloads=cc_compatibility_proxy)
query_args=("${common_args[@]}")
common_args+=(
  --spawn_strategy=sandboxed
  --jobs=4
  --local_resources=memory=4096
  --symlink_prefix=/
)
host_machine="$(uname -m)"
qemu_aarch64="${QEMU_AARCH64:-qemu-aarch64}"
if [[ ${short_uname} != Linux || ${host_machine} != x86_64 ]]; then
  echo >&2 "Run the musl integration tests on Linux x86_64 with qemu-aarch64."
  exit 1
fi
execution_root="$("${bazel}" --bazelrc=/dev/null info "${common_args[@]}" execution_root)"
if ! command -v "${qemu_aarch64}" >/dev/null; then
  echo >&2 "ARM64 execution needs qemu-aarch64; install qemu-user or set QEMU_AARCH64."
  exit 1
fi

for target_arch in x86_64 aarch64; do
  platform="@toolchains_llvm//platforms:linux-${target_arch}"
  case "${target_arch}" in
  x86_64) elf_arch='x86-64' ;;
  aarch64) elf_arch='(aarch64|ARM aarch64)' ;;
  *) exit 1 ;;
  esac
  for linkage in dynamic static; do
    build_args=("${common_args[@]}" "--platforms=${platform}")
    if [[ ${linkage} == static ]]; then
      build_args+=(--features=fully_static_link)
    fi
    echo "Testing musl C/C++ (${target_arch}, ${linkage}) under sandboxing"
    "${bazel}" --bazelrc=/dev/null test "${build_args[@]}" \
      --nocache_test_results --test_output=all \
      "--test_env=QEMU_AARCH64=${qemu_aarch64}" //:smoke_test
    binary="$("${bazel}" --bazelrc=/dev/null cquery "${build_args[@]}" --output=files //:smoke)"
    binary="${execution_root}/${binary}"
    file "${binary}" | grep -E "ELF.*${elf_arch}"
    if [[ ${linkage} == static ]]; then
      if readelf -l "${binary}" | grep -q INTERP; then
        echo >&2 "Expected a fully static musl binary"
        exit 1
      fi
    else
      readelf -l "${binary}" | grep -F "/lib/ld-musl-${target_arch}.so.1"
    fi
  done
done

# Verify the explicit linker override is honored and still links musl code.
"${bazel}" --bazelrc=/dev/null test "${common_args[@]}" \
  --platforms=@toolchains_llvm//platforms:linux-x86_64 \
  --features=musl_system_linker --features=fully_static_link \
  --nocache_test_results --test_output=all //:smoke_test

# Also build with layering_check: target-specific libc++ headers must be in
# the toolchain's module map as well as the compile action's sandbox inputs.
"${bazel}" --bazelrc=/dev/null build "${common_args[@]}" \
  --platforms=@toolchains_llvm//platforms:linux-x86_64 \
  --features=layering_check --features=fully_static_link //:smoke

# An unmodified GNU configuration still uses the archive's libc++/compiler-rt
# and the host glibc, not any of the separately supplied musl artifacts.
gnu_args=(
  "${common_args[@]}"
  --platforms=@toolchains_llvm//platforms:linux-x86_64
  --extra_toolchains=@llvm_gnu//:cc-toolchain-x86_64-linux
)
"${bazel}" --bazelrc=/dev/null build "${gnu_args[@]}" //:smoke
binary="$("${bazel}" --bazelrc=/dev/null cquery "${gnu_args[@]}" --output=files //:smoke)"
readelf -l "${execution_root}/${binary}" | grep -F '/lib64/ld-linux-x86-64.so.2'
"${execution_root}/${binary}"

# Named-module support is gated by bazel_features in modules.bzl, not by
# Bzlmod. Query the declared targets so both gates use the same capability.
# Keep the query outside the conditional: loading failures must fail the test.
module_target="$("${bazel}" --bazelrc=/dev/null query "${query_args[@]}" \
  'filter("^//:module_smoke$", //:all)')"
if [[ -n ${module_target} ]]; then
  # The named-module pipeline copies compiler inputs while scanning deps.
  # Exercise that path too, not just ordinary compile and layering actions.
  echo "Testing named C++ modules with the supplied musl libc++"
  module_args=(
    "${common_args[@]}"
    --platforms=@toolchains_llvm//platforms:linux-x86_64
    --experimental_cpp_modules
    --features=cpp_modules
    --features=fully_static_link
    --cxxopt=-std=c++23
  )
  "${bazel}" --bazelrc=/dev/null build "${module_args[@]}" //:module_smoke
  binary="$("${bazel}" --bazelrc=/dev/null cquery "${module_args[@]}" --output=files //:module_smoke)"
  "${execution_root}/${binary}"
else
  echo "Skipping named C++ modules: this Bazel does not support the required attributes"
fi

# These are action checks only: the fixture does not contain libstdc++ 14.
# {triple} keeps its documented built-in GNU tuple despite the musl --target;
# {multiarch} and {version} describe a caller's custom sysroot layout.
template_args=(
  "${common_args[@]}"
  --platforms=@toolchains_llvm//platforms:linux-aarch64
  --extra_toolchains=@llvm_musl_templates//:cc-toolchain-aarch64-linux
)
compile_actions="$("${bazel}" --bazelrc=/dev/null aquery "${template_args[@]}" \
  --output=text 'mnemonic("CppCompile", //:template_probe)')"
link_actions="$("${bazel}" --bazelrc=/dev/null aquery "${template_args[@]}" \
  --output=text 'mnemonic("CppLink", //:template_probe)')"
grep -Fq -- '--target=aarch64-unknown-linux-musl' <<<"${compile_actions}"
grep -Fq -- '--target=aarch64-unknown-linux-musl' <<<"${link_actions}"
grep -Fq -- 'usr/include/c++/14/aarch64-custom-linux-musl' <<<"${compile_actions}"
grep -Eq -- '-L[^ ]*/usr/lib/gcc/aarch64-linux-gnu/14' <<<"${link_actions}"
grep -Eq -- '-B[^ ]*/usr/lib/aarch64-custom-linux-musl/14/' <<<"${link_actions}"
echo "Musl builds, runtime selection, linker override, and sysroot templates verified"

# A separate target runtime must not bypass immutable compiler requirements.
log="$(mktemp)"
trap 'rm -f "${log}"' EXIT
if "${bazel}" --bazelrc=/dev/null cquery "${common_args[@]}" \
  --features=test_compiler_restriction //:smoke >"${log}" 2>&1; then
  echo >&2 "ERROR: supplied target roots bypassed the compiler's requirements"
  exit 1
fi
cat "${log}"
grep -F "INCOMPATIBLE LLVM DISTRIBUTION" "${log}"
grep -F "feature 'test_compiler_restriction' must be disabled" "${log}"
