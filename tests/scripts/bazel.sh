# Copyright 2022 The Bazel Authors.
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

# shellcheck shell=bash

short_uname="$(uname -s)"
readonly short_uname

os="$(echo "${short_uname}" | tr "[:upper:]" "[:lower:]")"
readonly os

arch="$(uname -m)"
if [[ ${arch} == "x86_64" ]]; then
  arch="amd64"
elif [[ ${arch} == "aarch64" ]] || [[ ${arch} == "arm64" ]]; then
  arch="arm64"
else
  echo >&2 "Unknown architecture: ${arch}"
fi
readonly arch

# Use bazelisk to catch migration problems.
readonly bazelisk_version="v1.28.0"
readonly url="https://github.com/bazelbuild/bazelisk/releases/download/${bazelisk_version}/bazelisk-${os}-${arch}"
# Reuse is restricted to the driver's caller-owned private invocation directory.
# Standalone scripts retain fresh-download behavior, never trusting a cache hit
# in a shared TMPDIR, even when the bytes currently match the pinned digest.
bazelisk_reuse=0
bazelisk_directory="${TMPDIR:-/tmp}"
if [[ -n ${TEST_BAZELISK_DIR:-} ]]; then
  bazelisk_directory="${TEST_BAZELISK_DIR}"
  if [[ ! -d ${bazelisk_directory} || -L ${bazelisk_directory} || ! -O ${bazelisk_directory} ]]; then
    echo >&2 "TEST_BAZELISK_DIR must be a caller-owned private directory"
    return 1
  fi
  bazelisk_directory_mode="$(stat -L -c %a "${bazelisk_directory}" 2>/dev/null || stat -L -f %Lp "${bazelisk_directory}")" || return 1
  if [[ ! ${bazelisk_directory_mode} =~ ^[0-7]{3,4}$ ]] || (((8#${bazelisk_directory_mode} & 0077) != 0)); then
    echo >&2 "TEST_BAZELISK_DIR must not grant group/other access"
    return 1
  fi
  bazelisk_reuse=1
fi
bazelisk="${bazelisk_directory}/bazelisk-${bazelisk_version}-${os}-${arch}"
readonly bazelisk
case "${os}-${arch}" in
darwin-amd64) bazelisk_sha=8544859ba2420691c17ba8a5dd737afbe4a9c7914e8d9bb74c7813430b8ae6d9 ;;
darwin-arm64) bazelisk_sha=805ce588778f5b48a6c3e4326061ce1ca2815a13172c47b97a1351bc6712c7cf ;;
linux-amd64) bazelisk_sha=1d03e564dab205d7da72fbbf506679931ab2b33bc2bc92d1dc886dfedb6ef8a7 ;;
linux-arm64) bazelisk_sha=534875f42090b9cb04742c37386585eb8ac1abda114285bcdcd825de54cfb9f5 ;;
*)
  echo >&2 "Unsupported Bazelisk host: ${os}-${arch}"
  return 1
  ;;
esac
readonly bazelisk_sha

_bazelisk_checksum_matches() {
  local checksum_output
  if command -v sha256sum >/dev/null; then
    checksum_output="$(sha256sum "$1")" || return 1
  else
    checksum_output="$(shasum -a 256 "$1")" || return 1
  fi
  [[ ${checksum_output%% *} == "${bazelisk_sha}" ]]
}

if [[ -e ${bazelisk} || -L ${bazelisk} ]]; then
  if [[ ! -f ${bazelisk} || -L ${bazelisk} || ! -O ${bazelisk} ]]; then
    echo >&2 "Refusing untrusted Bazelisk entry: ${bazelisk}"
    return 1
  fi
  chmod 700 "${bazelisk}" || return 1
fi

if [[ ${bazelisk_reuse} != 1 || ! -x ${bazelisk} ]] || ! _bazelisk_checksum_matches "${bazelisk}"; then
  # Never publish partial/unverified bytes, including when sourced without
  # errexit. Private download names also isolate concurrent local invocations.
  bazelisk_download="$(mktemp "${bazelisk}.download.XXXXXX")" || return 1
  if ! curl -L -sSf -o "${bazelisk_download}" "${url}" || ! _bazelisk_checksum_matches "${bazelisk_download}"; then
    echo >&2 "Bazelisk download or checksum verification failed: ${url}"
    rm -f -- "${bazelisk_download}"
    return 1
  fi
  if ! chmod 700 "${bazelisk_download}" || ! mv -f -- "${bazelisk_download}" "${bazelisk}"; then
    rm -f -- "${bazelisk_download}"
    return 1
  fi
fi
unset -f _bazelisk_checksum_matches

if [[ ${BAZEL_BATCH:-0} == 1 ]]; then
  export BAZELISK_BINARY="${bazelisk}"
  bazel="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/bazel_batch.sh"
else
  bazel="${bazelisk}"
fi
# Used by the scripts sourcing this helper.
# shellcheck disable=SC2034
readonly bazel

common_args=(
  # Also apply when a test deliberately runs with --bazelrc=/dev/null.
  "--http_connector_attempts=10"
  "--http_timeout_scaling=1.5"
  "--enable_bzlmod=true"
)
if [[ -n ${TEST_REPOSITORY_CACHE:-} ]]; then
  # Bazel otherwise stores extracted repositories under this shared cache too,
  # retaining several compiler copies after their scenario output roots expire.
  common_args+=("--repository_cache=${TEST_REPOSITORY_CACHE}" "--repo_contents_cache=")
fi

# shellcheck disable=SC2034
common_test_args=(
  "${common_args[@]}"
  "--symlink_prefix=/"
  "--color=yes"
  "--show_progress_rate_limit=30"
  "--keep_going"
  "--test_output=errors"
  # Exercise runtime tests on every invocation, including expected-failure probes.
  "--nocache_test_results"
  "--jobs=${TEST_JOBS:-4}"
  "--local_resources=memory=${TEST_MEMORY_MB:-4096}"
  "--features=layering_check"
  "--process_headers_in_dependencies"
)

# The ordinary test compiler is LLVM 19, whose LLD predates this SDK format.
# An explicit test-only feature keeps the base/packaged-linker configuration
# available for older SDKs and the negative compatibility probe.
native_sdk_linker_override=0
if [[ ${short_uname} == Darwin ]] && command -v xcrun >/dev/null; then
  # shellcheck source=tests/scripts/native_sdk_linker.sh
  source "${BASH_SOURCE[0]%/*}/native_sdk_linker.sh"
  # Version resolution and pure logic tests do not themselves need an SDK.
  if native_test_sdk="$(xcrun --show-sdk-path 2>/dev/null)" && native_sdk_requires_linker_override "${native_test_sdk}"; then
    native_sdk_linker_override=1
    common_test_args+=("--features=test_native_darwin_linker" "--host_features=test_native_darwin_linker")
  fi
fi
# Used by the explicit packaged-linker compatibility probe.
# shellcheck disable=SC2034
readonly native_sdk_linker_override

# Do not run autoconf to configure local CC toolchains.
export BAZEL_DO_NOT_DETECT_CPP_TOOLCHAIN=1
