#!/usr/bin/env bash
set -euo pipefail
scripts_dir="$(cd "${BASH_SOURCE[0]%/*}" && pwd)"
# shellcheck source=tests/scripts/bazel.sh
source "${scripts_dir}/bazel.sh"
if [[ ${short_uname} != Darwin || ${native_sdk_linker_override} != 1 ]]; then
  echo 'No arm64e.x1 SDK: the ordinary core scenarios retain packaged-linker execution.'
  exit 0
fi
cd "${scripts_dir}/.."
log="$(mktemp)"
trap 'rm -f "${log}"' EXIT
# Keep the incompatible packaged path tested explicitly, rather than silently
# losing it when the ordinary fixtures select Apple ld on a new native SDK.
if "${bazel}" --bazelrc=/dev/null build "${common_test_args[@]}" \
  --repo_env=LLVM_VERSION=19.1.7 \
  --features=-test_native_darwin_linker --host_features=-test_native_darwin_linker \
  --linkopt=-Wl,-v //:stdlib_bin >"${log}" 2>&1; then
  echo >&2 'Expected LLVM 19 packaged LLD to reject this SDK; update the compatibility probe if support changes.'
  exit 1
fi
grep -F 'LLD 19.1.7' "${log}"
grep -F 'unknown architecture' "${log}"
grep -F 'arm64e.x1' "${log}"
echo 'Verified the known packaged-LLD/SDK incompatibility; ordinary core tests exercise the native-linker override.'
