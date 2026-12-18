#!/bin/bash
set -euo pipefail

scripts_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/scripts/bazel.sh
source "${scripts_dir}/bazel.sh"
cd "${scripts_dir}/../darwin_linux"

# The pinned generated SDK and Kido guest are macOS arm64, not arbitrary Apple
# platforms. Keep their deployment target consistent with the compiler triple.
common_test_args+=("--lockfile_mode=off" "--macos_minimum_os=13.0" "--repositories_without_autoloads=cc_compatibility_proxy")
"${bazel}" --bazelrc=/dev/null test "${common_test_args[@]}" \
  //:execution_test //:host_consumer_test

# Inspect actual transitioned actions, not a separately configured toolchain.
actions="$(mktemp)"
trap 'rm -f "${actions}"' EXIT
"${bazel}" --bazelrc=/dev/null aquery "${common_test_args[@]}" \
  --output=jsonproto 'mnemonic("Cpp(Link|Archive)", deps(//:run_payload))' >"${actions}"
python3 "${scripts_dir}/check_darwin_actions.py" "${actions}"

payload="$("${bazel}" --bazelrc=/dev/null cquery "${common_test_args[@]}" \
  --output=files 'labels(binary, //:run_payload)')"
execution_root="$("${bazel}" --bazelrc=/dev/null info "${common_args[@]}" --lockfile_mode=off execution_root)"
file "${execution_root}/${payload}" | tee /dev/stderr | grep -Eq 'Mach-O 64-bit (arm64 executable|executable arm64)'
