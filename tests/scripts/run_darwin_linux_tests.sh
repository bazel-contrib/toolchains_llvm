#!/bin/bash
set -euo pipefail

scripts_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=tests/scripts/bazel.sh
source "${scripts_dir}/bazel.sh"
cd "${scripts_dir}/../darwin_linux"

# The pinned generated SDK and Kido guest are macOS arm64, not arbitrary Apple
# platforms. Keep their deployment target consistent with the compiler triple.
common_test_args+=("--lockfile_mode=off" "--macos_minimum_os=13.0" "--repositories_without_autoloads=cc_compatibility_proxy")
if [[ ${short_uname} == Linux ]]; then
  # A generator and test can each boot a heavyweight guest. Match the verified
  # serial Linux setup instead of overcommitting a small hosted runner.
  common_test_args+=("--jobs=1" "--local_test_jobs=1")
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

execution_root="$("${bazel}" --bazelrc=/dev/null info "${common_args[@]}" --lockfile_mode=off execution_root)"
if [[ ${short_uname} == Linux ]]; then
  "${bazel}" --bazelrc=/dev/null aquery "${common_test_args[@]}" \
    --output=jsonproto 'mnemonic("DarwinGenerate", deps(//:host_consumer_test))' >"${runtime_actions}"
  "${bazel}" --bazelrc=/dev/null cquery "${common_test_args[@]}" \
    --output=files 'filter(".*:linux_(amd64|arm64)_source_cli$", deps(//:host_consumer_test))' >"${runtime_files}"
  python3 "${scripts_dir}/check_darwin_runtime.py" "${runtime_actions}" "${runtime_files}"

  # Exercise the linked CLI used by the generator, including the version patch.
  version="$(sed -nE 's|.*github\.com/kido-sh/kido v([^[:space:]]+).*|\1|p' go.mod)"
  while IFS= read -r cli; do
    actual="$("${execution_root}/${cli}" --version)"
    if [[ ${actual} != "kido version ${version}" ]]; then
      echo "Expected Kido ${version} from go.mod, got '${actual}'" >&2
      exit 1
    fi
  done <"${runtime_files}"
fi

payload="$("${bazel}" --bazelrc=/dev/null cquery "${common_test_args[@]}" \
  --output=files 'labels(binary, //:run_payload)')"
bash "${scripts_dir}/assert_file_type.sh" "${execution_root}/${payload}" 'Mach-O 64-bit (arm64 executable|executable arm64)'

# Absolute mode creates no libtool wrapper. Compile/link directly for Darwin
# without another guest boot, and inspect the real distribution tool path.
absolute_args=("${common_test_args[@]}" --platforms=@rules_kido//platforms:darwin_arm64 --features=darwin_absolute_paths)
"${bazel}" --bazelrc=/dev/null build "${absolute_args[@]}" //:payload
"${bazel}" --bazelrc=/dev/null aquery "${absolute_args[@]}" \
  --output=jsonproto 'mnemonic("Cpp(Link|Archive)", deps(//:payload))' >"${actions}"
distribution_archiver="$("${bazel}" --bazelrc=/dev/null cquery "${absolute_args[@]}" \
  --output=files @llvm_darwin_llvm//:bin/llvm-libtool-darwin)"
# Match the repository path used by rctx.path. With Bazel 9's contents
# cache the repository itself can be a symlink to the shared extraction.
output_base="$("${bazel}" --bazelrc=/dev/null info "${common_args[@]}" --lockfile_mode=off output_base)"
# Absolute-mode inputs need not be staged under execution_root/external.
expected_binary="${output_base}/${distribution_archiver}"
python3 "${scripts_dir}/check_darwin_actions.py" "${actions}" --absolute --expected-archiver "${expected_binary}"
