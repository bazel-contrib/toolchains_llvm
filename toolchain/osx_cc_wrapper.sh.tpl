#!/bin/bash
#
# Copyright 2015 The Bazel Authors. All rights reserved.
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

# OS X relpath is not really working. This is a wrapper script around gcc
# to simulate relpath behavior.
#
# This wrapper uses install_name_tool to replace all paths in the binary
# (bazel-out/.../path/to/original/library.so) by the paths relative to
# the binary. It parses the command line to behave as rpath is supposed
# to work.
#
# See https://blogs.oracle.com/dipol/entry/dynamic_libraries_rpath_and_mac
# on how to set those paths for Mach-O binaries.

# shellcheck disable=SC1083

set -euo pipefail

INSTALL_NAME_TOOL="/usr/bin/install_name_tool"

LIBS=
LIB_DIRS=
RPATHS=
OUTPUT=
NOT_LINKING=
LINKER_PATH=
LINKER_FLAVOR=
LTO_LIBRARY_SPECIFIED=
TARGET_TRIPLE=
NEXT_DRIVER_ARG=
CLEANUP_FILES=()

function cleanup() {
  if [[ ${#CLEANUP_FILES[@]} -gt 0 ]]; then
    rm -f "${CLEANUP_FILES[@]}"
  fi
}

trap cleanup EXIT

function parse_option() {
  local -r opt="$1"
  # Keep driver options distinct from arguments forwarded to another tool.
  # In particular, `-Xlinker -S` strips debug info; it is not compile-only.
  if [[ ${NEXT_DRIVER_ARG} == target ]]; then
    TARGET_TRIPLE=${opt}
    NEXT_DRIVER_ARG=
  elif [[ ${NEXT_DRIVER_ARG} == forwarded ]]; then
    if [[ ${opt} == "-lto_library" ]]; then
      LTO_LIBRARY_SPECIFIED=1
    fi
    NEXT_DRIVER_ARG=
  else
    case ${opt} in
    -c | -S | -E | -fsyntax-only | -M | -MM | --analyze | -emit-ast) NOT_LINKING=1 ;;
    --ld-path=*) LINKER_PATH=${opt#*=} ;;
    -fuse-ld=*) LINKER_FLAVOR=${opt#*=} ;;
    --target=*) TARGET_TRIPLE=${opt#*=} ;;
    -target | --target) NEXT_DRIVER_ARG=target ;;
    -Xlinker | -Xclang | -Xassembler | -Xpreprocessor) NEXT_DRIVER_ARG=forwarded ;;
    -Wl,*)
      case ,${opt#-Wl,}, in
      *,-lto_library,*) LTO_LIBRARY_SPECIFIED=1 ;;
      esac
      ;;
    esac
  fi

  if [[ ${OUTPUT} == "1" ]]; then
    OUTPUT=${opt}
  elif [[ ${opt} =~ ^-l(.*)$ ]]; then
    LIBS="${BASH_REMATCH[1]} ${LIBS}"
  elif [[ ${opt} =~ ^-L(.*)$ ]]; then
    LIB_DIRS="${BASH_REMATCH[1]} ${LIB_DIRS}"
  elif [[ ${opt} =~ ^\@loader_path/(.*)$ ]]; then
    RPATHS="${BASH_REMATCH[1]} ${RPATHS}"
  elif [[ ${opt} =~ ^-Wl,-rpath,\@loader_path/(.*)$ ]]; then
    RPATHS="${BASH_REMATCH[1]} ${RPATHS}"
  elif [[ ${opt} == "-o" ]]; then
    # output is coming
    OUTPUT=1
  fi
}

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
  toolchain_path_prefix_abs="$(cd "${toolchain_path_prefix}" && pwd -P)/"
else
  toolchain_path_prefix_abs="${toolchain_path_prefix}"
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
  elif [[ ${opt} == "--ld-path=ld.lld" || ${opt} == "--ld-path=ld64.lld" ]]; then
    local ld_name=${opt#--ld-path=}
    echo "--ld-path=${toolchain_path_prefix_abs}bin/${ld_name}"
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
      printf '%s\n' "${opt}" >>"${tmpfile}"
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

# Clang's -no-canonical-prefixes makes its automatic -lto_library path relative
# to the execroot. Apple ld in CLT 26.2 ignores that relative path and uses its
# older libLTO instead, which cannot read newer LLVM bitcode. CLT 27 accepts the
# relative path. Pass the matching library's absolute path at execution time so
# both versions work without embedding a machine-specific path in the action.
# This also covers bitcode from libraries when the link has no explicit -flto.
case ${TARGET_TRIPLE} in
"" | *-apple-* | *-darwin*) darwin_target=1 ;;
*) darwin_target= ;;
esac
case ${LINKER_PATH:-${LINKER_FLAVOR}} in
*lld) uses_lld=1 ;;
*) uses_lld= ;;
esac
if [[ -n ${darwin_target} && -z ${NOT_LINKING} && -z ${uses_lld} && -z ${LTO_LIBRARY_SPECIFIED} && -f "${toolchain_path_prefix}lib/libLTO.dylib" ]]; then
  # The last -lto_library wins. Separate arguments preserve spaces and commas.
  cmd+=("-Xlinker" "-lto_library" "-Xlinker" "${toolchain_path_prefix_abs}lib/libLTO.dylib")
fi

# Call the C++ compiler.
"${cmd[@]}"

# Generate an empty file if header processing succeeded.
if [[ "${OUTPUT}" == *.h.processed ]]; then
  echo -n >"${OUTPUT}"
fi

function get_library_path() {
  for libdir in ${LIB_DIRS}; do
    if [[ -f "${libdir}/lib$1".so ]]; then
      echo "${libdir}/lib$1.so"
    elif [[ -f "${libdir}"/lib"$1".dylib ]]; then
      echo "${libdir}/lib$1.dylib"
    fi
  done
}

# A convenient method to return the actual path even for non symlinks
# and multi-level symlinks.
function get_realpath() {
  local previous="$1"
  local next
  next="$(readlink "${previous}")"
  while [[ -n ${next} ]]; do
    previous="${next}"
    next=$(readlink "${previous}")
  done
  echo "${previous}"
}

# Get the path of a lib inside a tool
function get_otool_path() {
  # the lib path is the path of the original lib relative to the workspace
  get_realpath "$1" | sed 's|^.*/bazel-out/|bazel-out/|'
}

# Do replacements in the output
for rpath in ${RPATHS}; do
  for lib in ${LIBS}; do
    unset libname
    if [[ -f "$(dirname "${OUTPUT}")/${rpath}/lib${lib}.so" ]]; then
      libname="lib${lib}.so"
    elif [[ -f "$(dirname "${OUTPUT}")/${rpath}/lib${lib}.dylib" ]]; then
      libname="lib${lib}.dylib"
    fi
    # ${libname-} --> return $libname if defined, or undefined otherwise. This is to make
    # this set -e friendly
    if [[ -n ${libname-} ]]; then
      libpath="$(get_library_path "${lib}")"
      if [[ -n ${libpath} ]]; then
        otool_path="$(get_otool_path "${libpath}")"
        "${INSTALL_NAME_TOOL}" -change "${otool_path}" \
          "@loader_path/${rpath}/${libname}" "${OUTPUT}"
      fi
    fi
  done
done

# Sanitizer runtimes (e.g. libclang_rt.asan_osx_dynamic.dylib) are linked with an
# `@rpath/<name>` install name, and Clang adds a *toolchain-relative* LC_RPATH
# (`external/.../lib/clang/<v>/lib/darwin`) that only resolves when the process's
# working directory is the execroot -- true at link time, but not when a test
# runs from its runfiles, so the dylib is "not loaded" at runtime. Add an
# `@loader_path`-relative LC_RPATH to the toolchain's compiler-rt darwin dir so
# `@rpath` resolves regardless of the working directory -- no absolute paths
# (which break the sandbox) and no copying the dylib into runfiles. Only for the
# hermetic (relative-prefix) toolchain; the host toolchain finds it normally.
if [[ ${toolchain_path_prefix} != /* ]] && [[ -n ${OUTPUT} && ${OUTPUT} != "1" && -f ${OUTPUT} ]]; then
  if /usr/bin/otool -L "${OUTPUT}" 2>/dev/null | grep -q '@rpath/libclang_rt\.'; then
    output_dir="$(dirname_shim "${OUTPUT}")"
    # One `../` per component of OUTPUT's dir climbs from `@loader_path` back to
    # the execroot, which is also where `external/...` (the toolchain) lives.
    loader_to_execroot=""
    IFS='/' read -ra output_parts <<<"${output_dir}"
    for _part in "${output_parts[@]}"; do
      loader_to_execroot="../${loader_to_execroot}"
    done
    for darwin_dir in "${toolchain_path_prefix}"lib/clang/*/lib/darwin; do
      [[ -d ${darwin_dir} ]] || continue
      "${INSTALL_NAME_TOOL}" -add_rpath \
        "@loader_path/${loader_to_execroot}${darwin_dir}" "${OUTPUT}" 2>/dev/null || true
    done
  fi
fi
