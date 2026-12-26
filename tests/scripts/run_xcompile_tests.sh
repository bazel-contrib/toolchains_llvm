#!/bin/bash
# Copyright 2021 The Bazel Authors.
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
source "${scripts_dir}/bazel.sh"
"${bazel}" version

cd "${scripts_dir}"

# The opt-in sysroot must declare the header itself, without the directory
# or the generated BUILD file. The normal tests still exercise directory inputs.
sysroot_inputs="$("${bazel}" --bazelrc=/dev/null query "${common_args[@]}" \
  'labels(srcs, @sysroot_file_inputs//sysroot)')"
if [[ ${sysroot_inputs} != "@sysroot_file_inputs//sysroot:usr/include/stdio.h" ]]; then
  echo >&2 "Unexpected sysroot inputs: ${sysroot_inputs}"
  exit 1
fi

# Returns the absolute path of a cross-compiled binary. The cross-compiled
# output lands in the host-configuration bazel-bin (the `--platforms` flag does
# not change the output directory mnemonic here), so we resolve it with
# `bazel info bazel-bin` using only common_args. We must not pass `--platforms`
# to `info`, as it resolves the label against the wrong repo mapping and fails.
# `info bazel-bin` returns an absolute path; cquery's --output=files would be
# relative to the workspace root, which breaks since this script runs from a
# subdirectory.
binpath_for() {
  local bazel_bin
  bazel_bin="$("${bazel}" --bazelrc=/dev/null info "${common_args[@]}" bazel-bin)"
  echo "${bazel_bin}/${1:-stdlib_test}"
}

# Both sysroots expose a single input. Only the directory is an umbrella.
"${bazel}" --bazelrc=/dev/null build "${common_test_args[@]}" \
  //sysroot_inputs:one_header //sysroot_inputs:directory
map_dir="$(binpath_for sysroot_inputs)"
grep -E 'textual header ".*/sysroot/usr/include/stdio.h"$' "${map_dir}/one_header.modulemap"
grep -E 'umbrella ".*/sysroot"$' "${map_dir}/directory.modulemap"

# Runs the cross-compiled binary inside a container for the matching platform.
# Skipped in CI because the macOS GitHub Action runners do not have docker.
check_with_image() {
  local docker_platform="$1"
  local image="$2"
  local binpath="$3"
  local expected_linkage="$4"
  if [[ ${short_uname} == Linux ]]; then
    # CI used to verify ELF type only. Run the same binaries as well, using
    # the declared sysroot's loader instead of accidentally testing host glibc.
    bash "${scripts_dir}/assert_elf_linkage.sh" "${binpath}" "${expected_linkage}"
    local target_arch triple sysroot_repo sysroot execution_root
    case "${docker_platform}" in
    linux/amd64)
      target_arch=x86_64
      triple=x86_64-linux-gnu
      sysroot_repo=@org_chromium_sysroot_linux_x64//sysroot
      ;;
    linux/arm64)
      target_arch=aarch64
      triple=aarch64-linux-gnu
      sysroot_repo=@org_chromium_sysroot_linux_arm64//sysroot
      ;;
    *)
      echo >&2 "Unknown cross-execution platform: ${docker_platform}"
      return 1
      ;;
    esac
    sysroot_repo="${5:-${sysroot_repo}}"
    local runner=()
    local current_arch
    current_arch="$(uname -m)"
    if [[ ${current_arch} != "${target_arch}" ]]; then
      command -v "qemu-${target_arch}" >/dev/null
      runner+=("qemu-${target_arch}")
    fi
    if [[ ${expected_linkage} == dynamic ]]; then
      sysroot="$("${bazel}" --bazelrc=/dev/null cquery "${common_args[@]}" \
        --output=files "${sysroot_repo}")"
      execution_root="$("${bazel}" --bazelrc=/dev/null info "${common_args[@]}" execution_root)"
      sysroot="${execution_root}/${sysroot}"
      local loader
      if [[ ${target_arch} == x86_64 ]]; then
        loader="${sysroot}/lib/${triple}/ld-linux-x86-64.so.2"
      else
        loader="${sysroot}/lib/${triple}/ld-linux-aarch64.so.1"
      fi
      runner+=("${loader}" --library-path "${sysroot}/lib/${triple}:${sysroot}/usr/lib/${triple}")
    fi
    local output
    output="$("${runner[@]}" "${binpath}")"
    if [[ ${output} != 'Hello World!' ]]; then
      echo >&2 "Unexpected cross-binary output: ${output}"
      return 1
    fi
    echo "Executed ${docker_platform} binary and verified output"
    return
  fi
  if "${CI:-false}"; then
    return
  fi
  docker run --rm -it --platform="${docker_platform}" \
    --mount "type=bind,source=${binpath},target=/stdlib_test" "${image}" /stdlib_test
}

# Cross-compiles //:stdlib_test for a target and verifies the produced binary is
# an ELF for the expected architecture, both with dynamically and statically
# linked system libraries.
#
# Args:
#   1: bazel target platform label
#   2: cc toolchain label for the sysroot toolchain
#   3: regex matched against `file` output to assert the ELF architecture
#   4: docker --platform value used to smoke-test the binary
xcompile_test() {
  local platform="$1"
  local toolchain="$2"
  local arch_regex="$3"
  local docker_platform="$4"

  local build_args=(
    "${common_args[@]}"
    "--jobs=${TEST_JOBS:-4}"
    "--local_resources=memory=${TEST_MEMORY_MB:-4096}"
    --platforms="${platform}"
    --symlink_prefix=/
    --color=yes
    --show_progress_rate_limit=30
  )

  echo ""
  echo "Testing ${platform}: static linked user libraries and dynamic linked system libraries"
  "${bazel}" --bazelrc=/dev/null build "${build_args[@]}" --extra_toolchains="${toolchain}" //:stdlib_test
  local binpath
  binpath="$(binpath_for)"
  bash "${scripts_dir}/assert_file_type.sh" "${binpath}" "${arch_regex}"
  check_with_image "${docker_platform}" "gcr.io/distroless/cc-debian11" "${binpath}" dynamic # Need glibc image for system libraries.

  local glibc_repo="@glibc_${platform##*-}//sysroot"
  local mode symbols
  local glibc_args=("${build_args[@]}" --extra_toolchains=@llvm_overlay//:all --spawn_strategy=sandboxed)
  for mode in overlay glibc_only; do
    echo "Testing ${platform}: packaged glibc (${mode})"
    if [[ ${mode} == glibc_only ]]; then
      glibc_args+=(--features=test_glibc_only)
    fi
    "${bazel}" --bazelrc=/dev/null build "${glibc_args[@]}" //libc_overlay:probe
    binpath="$(binpath_for libc_overlay/probe)"
    if [[ ${short_uname} == Linux ]]; then
      # Local definitions live in .symtab. Only .dynsym reliably carries
      # the GLIBC version suffixes on imported symbols with LLD.
      symbols="$(readelf --wide --syms "${binpath}")"
      if [[ ${mode} == overlay ]]; then
        grep -E 'FUNC +LOCAL +HIDDEN +[0-9]+ +strlen$' <<<"${symbols}"
        grep -E 'FUNC +LOCAL +HIDDEN +[0-9]+ +round$' <<<"${symbols}"
      else
        grep -E 'UND +strlen@GLIBC_' <<<"${symbols}"
        grep -E 'UND +round@GLIBC_' <<<"${symbols}"
      fi
      grep -E 'UND +fopen@GLIBC_' <<<"${symbols}"
    fi
    check_with_image "${docker_platform}" "debian:bookworm-slim" "${binpath}" dynamic "${glibc_repo}"
  done

  echo ""
  echo "Testing ${platform}: static linked user and system libraries"
  build_args+=(
    --features=fully_static_link
  )
  "${bazel}" --bazelrc=/dev/null build "${build_args[@]}" --extra_toolchains="${toolchain}" //:stdlib_test
  binpath="$(binpath_for)"
  bash "${scripts_dir}/assert_file_type.sh" "${binpath}" "${arch_regex}"
  check_with_image "${docker_platform}" "gcr.io/distroless/static-debian11" "${binpath}" static
}

xcompile_test \
  "@toolchains_llvm//platforms:linux-x86_64" \
  "@llvm_toolchain_with_sysroot//:cc-toolchain-x86_64-linux" \
  "ELF.*x86-64" \
  "linux/amd64"

xcompile_test \
  "@toolchains_llvm//platforms:linux-aarch64" \
  "@llvm_toolchain_with_sysroot//:cc-toolchain-aarch64-linux" \
  "ELF.*(aarch64|ARM aarch64)" \
  "linux/arm64"
