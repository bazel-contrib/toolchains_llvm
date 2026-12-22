#!/bin/bash
set -euo pipefail

scripts_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/scripts/bazel.sh
source "${scripts_dir}/bazel.sh"
cd "${scripts_dir}/../darwin_linux"

# The pinned generated SDK and Kido guest are macOS arm64, not arbitrary Apple
# platforms. Keep their deployment target consistent with the compiler triple.
common_test_args+=("--lockfile_mode=off" "--macos_minimum_os=13.0" "--repositories_without_autoloads=cc_compatibility_proxy" "--experimental_isolated_extension_usages")
if [[ ${short_uname} == Linux ]]; then
  # A generator and test can each boot a heavyweight guest. Match the verified
  # serial Linux setup instead of overcommitting a small hosted runner.
  common_test_args+=("--jobs=1" "--local_test_jobs=1")
  "${bazel}" --bazelrc=/dev/null test "${common_test_args[@]}" \
    --test_filter='^TestLinuxQEMUAccelConfig$' --test_arg=-test.v --test_output=all \
    @rules_kido//kido/private:tcg_clock_test
fi
"${bazel}" --bazelrc=/dev/null test "${common_test_args[@]}" \
  --runs_per_test=3 //:execution_test //:host_consumer_test

# Inspect actual transitioned actions, not a separately configured toolchain.
actions="$(mktemp)"
runtime_actions="$(mktemp)"
runtime_files="$(mktemp)"
trap 'rm -f -- "${actions}" "${runtime_actions}" "${runtime_files}"' EXIT
"${bazel}" --bazelrc=/dev/null aquery "${common_test_args[@]}" \
  --output=jsonproto 'mnemonic("Cpp(Link|Archive)", deps(//:run_payload))' >"${actions}"
expected_wrapper="$("${bazel}" --bazelrc=/dev/null cquery "${common_test_args[@]}" \
  --output=files @llvm_darwin//:bin/libtool)"
python3 "${scripts_dir}/check_darwin_actions.py" "${actions}" --expected-archiver "${expected_wrapper}"

if [[ ${short_uname} == Linux ]]; then
  "${bazel}" --bazelrc=/dev/null aquery "${common_test_args[@]}" \
    --output=jsonproto 'mnemonic("DarwinGenerate", deps(//:host_consumer_test))' >"${runtime_actions}"
  "${bazel}" --bazelrc=/dev/null cquery "${common_test_args[@]}" \
    --output=files 'filter(".*:linux_(amd64|arm64)_source_cli$", deps(//:host_consumer_test))' >"${runtime_files}"
  python3 "${scripts_dir}/check_darwin_runtime.py" "${runtime_actions}" "${runtime_files}"
fi

payload="$("${bazel}" --bazelrc=/dev/null cquery "${common_test_args[@]}" \
  --output=files 'labels(binary, //:run_payload)')"
execution_root="$("${bazel}" --bazelrc=/dev/null info "${common_args[@]}" --experimental_isolated_extension_usages --lockfile_mode=off execution_root)"
bash "${scripts_dir}/assert_file_type.sh" "${execution_root}/${payload}" 'Mach-O 64-bit (arm64 executable|executable arm64)'

# Absolute mode creates no libtool wrapper. Compile/link directly for Darwin
# without another guest boot, and inspect the real distribution tool path.
absolute_args=("${common_test_args[@]}" --platforms=@rules_kido//platforms:darwin_arm64 --features=darwin_absolute_paths)
"${bazel}" --bazelrc=/dev/null build "${absolute_args[@]}" //:payload
"${bazel}" --bazelrc=/dev/null aquery "${absolute_args[@]}" \
  --output=jsonproto 'mnemonic("Cpp(Link|Archive)", deps(//:payload))' >"${actions}"
distribution_archiver="$("${bazel}" --bazelrc=/dev/null cquery "${absolute_args[@]}" \
  --output=files @llvm_darwin_llvm//:bin/llvm-libtool-darwin)"
# Resolve the repository directory, but preserve the executable's basename:
# LLVM distributions may use a symlink to a multicall binary.
output_base="$("${bazel}" --bazelrc=/dev/null info "${common_args[@]}" --experimental_isolated_extension_usages --lockfile_mode=off output_base)"
# Absolute-mode inputs need not be staged under execution_root/external.
expected_binary="$(python3 -c 'from pathlib import Path; import sys; p = Path(sys.argv[1]) / sys.argv[2]; print(p.parent.resolve(strict=True) / p.name)' \
  "${output_base}" "${distribution_archiver}")"
python3 "${scripts_dir}/check_darwin_actions.py" "${actions}" --absolute --expected-archiver "${expected_binary}"
