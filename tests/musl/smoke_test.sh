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

runfiles="${TEST_SRCDIR}/${TEST_WORKSPACE}"
binary="${runfiles}/$1"
loader="${runfiles}/$2"
target_arch="$3"
host_arch="$(uname -m)"
runner=()
if [[ ${host_arch} != "${target_arch}" ]]; then
  if [[ ${target_arch} != aarch64 ]]; then
    echo >&2 "No execution runner configured for ${target_arch} on ${host_arch}"
    exit 1
  fi
  qemu="${QEMU_AARCH64:-qemu-aarch64}"
  if ! command -v "${qemu}" >/dev/null; then
    echo >&2 "ARM64 execution requires qemu-aarch64 or QEMU_AARCH64"
    exit 1
  fi
  runner+=("${qemu}")
fi

# Inspect the actual binary, not --features: this also handles fully static
# links enabled through toolchain configuration rather than a command flag.
program_headers="$(readelf -l "${binary}")"
if grep -q INTERP <<<"${program_headers}"; then
  if ! grep -Fq "/lib/ld-musl-${target_arch}.so.1" <<<"${program_headers}"; then
    echo >&2 "Expected the musl interpreter /lib/ld-musl-${target_arch}.so.1"
    printf >&2 '%s\n' "${program_headers}"
    exit 1
  fi
  runner+=("${loader}")
fi
runner+=("${binary}")

expect_run() {
  local expected_status="$1" expected_output="$2"
  shift 2
  local actual_status=0 output
  output="$("${runner[@]}" "$@" 2>&1)" || actual_status=$?
  if [[ ${actual_status} != "${expected_status}" || ${output} != "${expected_output}" ]]; then
    printf >&2 'Arguments: %s\nExpected status: %s\nActual status: %s\nExpected output:\n%s\nActual output:\n%s\n' \
      "$*" "${expected_status}" "${actual_status}" "${expected_output}" "${output}"
    exit 1
  fi
}

passed='C/C++ and exception checks passed'
usage='usage: smoke <integer> <integer> <exit-code:0..255>'
expect_run 0 "${passed}"
expect_run 0 "${passed}"$'\nsum=42' 19 23 0
expect_run 37 "${passed}"$'\nsum=-3' -10 7 37
expect_run 255 "${passed}"$'\nsum=0' 0 0 255
expect_run 64 "${usage}" not-an-integer 23 0
expect_run 64 "${usage}" 1 2 256
expect_run 64 "${usage}" 1
echo "Musl binary output, argument processing, and exit codes verified (${target_arch})"
