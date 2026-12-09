#!/bin/bash
#
# Copyright 2021 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# shellcheck disable=SC1083

set -euo pipefail

CLEANUP_FILES=()

function cleanup() {
  if [[ ${#CLEANUP_FILES[@]} -gt 0 ]]; then
    rm -f "${CLEANUP_FILES[@]}"
  fi
}

trap cleanup EXIT

# See note in toolchain/internal/configure.bzl where we define
# `wrapper_bin_prefix` for why this wrapper is needed.

# this script is located at either
# - <execroot>/external/<repo_name>/bin/<wrapper>
# - <runfiles>/<repo_name>/bin/<wrapper>
# The tool is located at
# - <execroot>/external/<repo_name2>/bin/%{tool_name}
# - <runfiles>/<repo_name2>/bin/%{tool_name}
#
# In both cases, getting to the tool can be done via
# Finding the current dir of this script,
# - <execroot>/external/<repo_name>/bin/
# - <runfiles>/<repo_name>/bin/
# going back 2 directories
# - <execroot>/external
# - <runfiles>
#
# Going into %{toolchain_path_prefix} without the `external/` prefix + `bin/%{tool_name}`
#

dirname_shim() {
  local path="$1"

  # Remove trailing slashes
  path="${path%/}"

  # If there's no slash, return "."
  if [[ "${path}" != */* ]]; then
    echo "."
    return
  fi

  # Remove the last component after the final slash
  path="${path%/*}"

  # If it becomes empty, it means root "/"
  echo "${path:-/}"
}

if [[ "${BASH_SOURCE[0]}" == "/"* ]]; then
  bash_source_abs="$(realpath "${BASH_SOURCE[0]}")"
  pwd_abs="$(realpath ".")"
  bash_source_rel=${bash_source_abs#"${pwd_abs}/"}
else
  bash_source_rel="${BASH_SOURCE[0]}"
fi
script_dir=$(dirname_shim "${bash_source_rel}")
toolchain_path_prefix="%{toolchain_path_prefix}"

# Sometimes this path may be an absolute path in which case we dont do anything because
# This is using the host toolchain to build.
if [[ ${toolchain_path_prefix} != /* ]]; then
  # shellcheck disable=SC2312
  toolchain_path_prefix="$(dirname_shim "$(dirname_shim "${script_dir}")")/${toolchain_path_prefix#external/}"
fi

# Auxiliary tools share the path lookup, but need their arguments passed unchanged.
tool_name="%{tool_name}"
if [[ ${tool_name} != "clang" ]]; then
  exec "${toolchain_path_prefix}bin/${tool_name}" "$@"
fi

if [[ ! -f ${toolchain_path_prefix}bin/clang ]]; then
  echo >&2 "ERROR: could not find clang; PWD=\"${PWD}\"; PATH=\"${PATH}\"; toolchain_path_prefix=${toolchain_path_prefix}."
  exit 5
fi

OUTPUT=

function parse_option() {
  local -r opt="$1"
  if [[ "${OUTPUT}" = "1" ]]; then
    OUTPUT=${opt}
  elif [[ "${opt}" = "-o" ]]; then
    # output is coming
    OUTPUT=1
  fi
}

function sanitize_option() {
  local -r opt=$1
  if [[ ${opt} == --toolchains_llvm-unsupported-msan=* ]]; then
    local -r target_os=${opt#*=}
    echo >&2 "************************************************************************"
    echo >&2 "FATAL ERROR: MEMORYSANITIZER (MSAN) IS NOT SUPPORTED FOR ${target_os} TARGETS"
    echo >&2 "THE REQUESTED BUILD WOULD NOT BE INSTRUMENTED; REFUSING TO CONTINUE"
    echo >&2 "************************************************************************"
    exit 86
  elif [[ ${opt} == */cc_wrapper.sh ]]; then
    printf "%s" "${toolchain_path_prefix}bin/clang"
  elif [[ ${opt} == --ld-path=bin/linkers/* ]]; then
    printf "%s" "--ld-path=${script_dir}/${opt#--ld-path=bin/}"
  elif [[ ${opt} =~ ^-fsanitize-(ignore|black)list=[^/] ]] && [[ ${script_dir} == /* ]]; then
    # shellcheck disable=SC2206
    parts=(${opt/=/ }) # Split flag name and value into array.
    # shellcheck disable=SC2312
    printf "%s" "${parts[0]}=$(dirname_shim "$(dirname_shim "$(dirname_shim "${script_dir}")")")/${parts[1]}"
  else
    printf "%s" "${opt}"
  fi
}

cmd=()
for ((i = 0; i <= $#; i++)); do
  if [[ ${!i} == @* && -r "${!i:1}" ]]; then
    # Create a new, sanitized file.
    tmpfile=$(mktemp)
    CLEANUP_FILES+=("${tmpfile}")
    # `read` fails on a last line that has no trailing newline, so that line (the last argument) was dropped
    # (#971). Read from a copy and append the missing newline. Copying first keeps response files that can be
    # read only once (a pipe) working.
    rspfile=$(mktemp)
    CLEANUP_FILES+=("${rspfile}")
    cat <"${!i:1}" >"${rspfile}"
    last_byte="$(tail -c 1 "${rspfile}")"
    if [[ -n "${last_byte}" ]]; then
      echo >>"${rspfile}"
    fi
    while IFS= read -r opt; do
      opt="$(
        set -e
        sanitize_option "${opt}"
      )"
      parse_option "${opt}"
      echo "${opt}" >>"${tmpfile}"
    done <"${rspfile}"
    cmd+=("@${tmpfile}")
  else
    opt="$(
      set -e
      sanitize_option "${!i}"
    )"
    parse_option "${opt}"
    cmd+=("${opt}")
  fi
done

# Call the C++ compiler.
"${cmd[@]}"

# Generate an empty file if header processing succeeded.
if [[ "${OUTPUT}" == *.h.processed ]]; then
  echo -n >"${OUTPUT}"
fi
