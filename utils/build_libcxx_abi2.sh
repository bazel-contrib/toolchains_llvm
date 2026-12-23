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

# Build a self-contained target_toolchain_root for the native Linux host.
set -euo pipefail

if [[ $# != 2 ]]; then
  echo >&2 "Usage: $0 PATH_TO_LLVM_23.1.5 OUTPUT.tar.gz"
  exit 2
fi
llvm="$(cd "$1" && pwd -P)"
output="$2"
version=23.1.5
source_sha256=fb50b1eac93ddeb3aa8dab4cfe324dff74f4a9c2bdee6160c9e36188f8d06a6e
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
host="$(uname -s)"
compiler_version="$("${llvm}/bin/clang" -dumpversion)"
if [[ ${host} != Linux || ${compiler_version} != "${version}" ]]; then
  echo >&2 "Use a native Linux LLVM ${version} installation with compiler-rt."
  exit 1
fi
if [[ -e ${output} || -L ${output} ]]; then
  echo >&2 "Refusing to overwrite ${output}"
  exit 1
fi
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
prefix="${work}/runtime"
source_archive="${work}/source.tar.xz"
curl -fsSL --retry 3 -o "${source_archive}" \
  "https://github.com/llvm/llvm-project/releases/download/llvmorg-${version}/llvm-project-${version}.src.tar.xz"
echo "${source_sha256}  ${source_archive}" | sha256sum --check
tar -xJf "${source_archive}" -C "${work}" --strip-components=1

# Build the entire C++ runtime together. Changing only the installed headers
# would leave out-of-line library definitions in the old inline namespace.
cmake -S "${work}/runtimes" -B "${work}/build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER="${llvm}/bin/clang" \
  -DCMAKE_CXX_COMPILER="${llvm}/bin/clang++" \
  -DCMAKE_INSTALL_PREFIX="${prefix}" \
  -DLLVM_ENABLE_RUNTIMES='libunwind;libcxxabi;libcxx' \
  -DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=OFF \
  -DLLVM_INCLUDE_TESTS=OFF \
  -DLIBCXX_ABI_VERSION=2 \
  -DLIBCXX_ENABLE_SHARED=OFF \
  -DLIBCXXABI_ENABLE_SHARED=OFF \
  -DLIBCXXABI_USE_LLVM_UNWINDER=ON \
  -DLIBUNWIND_ENABLE_SHARED=OFF
cmake --build "${work}/build" --parallel "${CMAKE_BUILD_PARALLEL_LEVEL:-4}" --target install

for archive in libc++.a libc++abi.a libunwind.a; do
  test -s "${prefix}/lib/${archive}"
done
grep -Eq '^#define _LIBCPP_ABI_VERSION +2$' "${prefix}/include/c++/v1/__config_site"

# A separate target root also owns the resource headers and compiler-rt.
mkdir -p "${prefix}/lib/clang" "${prefix}/bin" "${prefix}/licenses"
cp -aL "${llvm}/lib/clang/23" "${prefix}/lib/clang/23"
for project in libcxx libcxxabi libunwind clang compiler-rt; do
  cp "${work}/${project}/LICENSE.TXT" "${prefix}/licenses/${project}.txt"
done
# The distribution template expects a nonempty bin glob even for runtime roots.
echo "Use the execution toolchain's compiler." >"${prefix}/bin/runtime-only.txt"
sed 's/{LLVM_VERSION}/23/g' "${root}/toolchain/BUILD.llvm_repo.tpl" >"${prefix}/BUILD.bazel"
touch "${prefix}/REPO.bazel"
# Publish a complete archive on the destination filesystem. A concurrent
# builder can win the name during the build, so the early check is not enough.
stage="$(mktemp -d -- "${output}.tmp.XXXXXXXX")"
trap 'rm -rf -- "${work}" "${stage}"' EXIT
tar -czf "${stage}/runtime.tar.gz" -C "${prefix}" .
ln -T -- "${stage}/runtime.tar.gz" "${output}"
sha256sum -- "${output}"
