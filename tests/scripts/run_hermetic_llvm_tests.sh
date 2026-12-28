#!/bin/bash
set -euo pipefail

scripts_dir="${BASH_SOURCE[0]%/*}"
# shellcheck source=tests/scripts/bazel.sh
source "${scripts_dir}/bazel.sh"
cd "${scripts_dir}/../hermetic_llvm"

# Keep rules_cc's Bazel 8 compatibility proxy consistent with the focused suites.
common_test_args+=("--repositories_without_autoloads=cc_compatibility_proxy" "--lockfile_mode=off")
# Exercise compiler versions, exact fourth-component pins and automatic upgrades. Checking
# Clang's patch version in the source prevents a silent fallback to an older
# archive (or a compiler outside this catalogue) from passing.
for selection in "23.1.2" "23.1.6" "23.1.6.1" "23.1.6.2" "23.1.8" "latest:major==23" "23.1.8.1"; do
  if [[ ${selection} == "latest:major==23" ]]; then
    patchlevel=8
  else
    patchlevel="${selection#23.1.}"
    patchlevel="${patchlevel%%.*}"
  fi
  version_args=("--repo_env=LLVM_VERSION=${selection}" "--copt=-DEXPECTED_LLVM_PATCHLEVEL=${patchlevel}")
  echo "Testing hermetic-llvm ${selection} (expected Clang 23.1.${patchlevel})"
  "${bazel}" --bazelrc=/dev/null test "${common_test_args[@]}" "${version_args[@]}" \
    --spawn_strategy=sandboxed --nocache_test_results //:stdlib_test
  if [[ ${selection} == 23.1.*.* ]]; then
    # Resolve through the active repository mapping, not a glob that might
    # include stale repositories from another Bazel version/module mode.
    clang_path="$("${bazel}" --bazelrc=/dev/null cquery "${common_test_args[@]}" "${version_args[@]}" \
      --output=files @llvm_toolchain_llvm//:bin/clang)"
    execution_root="$("${bazel}" --bazelrc=/dev/null info "${common_args[@]}" \
      "--repo_env=LLVM_VERSION=${selection}" execution_root)"
    metadata="${execution_root}/$(dirname "$(dirname "${clang_path}")")/distribution_metadata.json"
    jq -e --arg expected "${selection}" '.package_version == $expected' "${metadata}"
  fi
done

# No sanitizer runtimes are shipped with this compiler-only profile. Reject
# the request at analysis time, before an obscure missing-library link error.
log="$(mktemp)"
trap 'rm -f "${log}"' EXIT
if "${bazel}" --bazelrc=/dev/null test "${common_test_args[@]}" "${version_args[@]}" \
  --features=asan //:stdlib_test >"${log}" 2>&1; then
  echo "ERROR: compiler-only catalogue unexpectedly accepted ASan" >&2
  exit 1
fi
cat "${log}"
grep -F "INCOMPATIBLE LLVM DISTRIBUTION" "${log}"
grep -F "feature 'asan' must be disabled" "${log}"

system_name="$(uname -s)"
if [[ ${system_name} == "Linux" ]]; then
  # The inactive override must not break the normal build above. When
  # selected, its inherited archive metadata must reject bundled libc++.
  if "${bazel}" --bazelrc=/dev/null test "${common_test_args[@]}" "${version_args[@]}" \
    --features=test_bad_stdlib //:stdlib_test >"${log}" 2>&1; then
    echo "ERROR: compiler-only catalogue unexpectedly accepted bundled libc++" >&2
    exit 1
  fi
  cat "${log}"
  grep -F "INCOMPATIBLE LLVM DISTRIBUTION" "${log}"
  grep -F "stdlib 'builtin-libc++' is not supported" "${log}"
fi
