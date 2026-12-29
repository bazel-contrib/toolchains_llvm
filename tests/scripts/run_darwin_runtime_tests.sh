#!/bin/bash
# Exercise a local Darwin runtime through the same extension as consumers.
set -euo pipefail
catalog="$(realpath "${1:?supply the generated runtime JSON}")"
compiler="${2:?supply the hermetic-LLVM compiler package X.Y.Z.R}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
host="$(uname -sm)"
test "${host}" = "Darwin arm64"
cp "${root}"/tests/hermetic_llvm/{BUILD.bazel,*.cc,*.c} "${tmp}/"
cd "${tmp}"
printf '\n#include <sanitizer/asan_interface.h>\n#include <sanitizer/lsan_interface.h>\n' >>cpp_part.cc
jq --arg url "file://${catalog%.json}.tar.zst" '.target_runtimes[].url = $url' "${catalog}" >runtime.json
cat >MODULE.bazel <<'MODULE'
module(name = "darwin_runtime_test")
bazel_dep(name = "toolchains_llvm", version = "0.0.0")
bazel_dep(name = "rules_cc", version = "0.2.31")
llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(
    name = "tc",
    extra_runtime_catalogs = ["//:runtime.json"],
    linker = {"darwin-aarch64": "auto"},
    llvm_source = "hermetic",
    llvm_version = "getenv(LLVM_VERSION)",
)
use_repo(llvm, "tc", "tc_llvm")
register_toolchains("@tc//:all")
MODULE
export LLVM_VERSION="${compiler}"
flags=(--override_module="toolchains_llvm=${root}" --repo_env="LLVM_VERSION=${compiler}"
  --macos_minimum_os=11.0 --features=layering_check --copt="-DEXPECTED_LLVM_PATCHLEVEL=$(cut -d. -f3 <<<"${compiler}")" -c opt)
for feature in thin_lto asan ubsan tsan; do
  bazel test "${flags[@]}" --features="${feature}" //:stdlib_test
  "${root}/tests/darwin_sdk_version_test.sh" bazel-bin/stdlib_test
  if [[ ${feature} != thin_lto ]]; then
    otool -L bazel-bin/stdlib_test | grep -F "libclang_rt.${feature}_osx_dynamic.dylib"
  fi
done
if bazel build "${flags[@]}" --features=msan //:stdlib_test >msan.log 2>&1; then
  echo "Unexpected Darwin MSan support" >&2
  exit 1
fi
grep -F 'MEMORYSANITIZER (MSAN) IS NOT SUPPORTED FOR DARWIN TARGETS' msan.log
mkdir profiles
bazel build "${flags[@]}" --fdo_instrument="${tmp}/profiles" //:stdlib_test @tc//:llvm-profdata
LLVM_PROFILE_FILE="${tmp}/profiles/test.profraw" bazel-bin/stdlib_test
profdata="$(bazel cquery "${flags[@]}" @tc//:llvm-profdata --output=starlark --starlark:expr='target.files_to_run.executable.path')"
"${profdata}" merge -o test.profdata profiles/*.profraw
bazel test "${flags[@]}" --fdo_optimize="${tmp}/test.profdata" //:stdlib_test
bazel run "${flags[@]}" @tc//:export_runtime -- --output=dist
cmp "${catalog%.json}.tar.zst" dist/*.tar.zst
jq -se 'length == 2 and .[0] == .[1]' runtime.json dist/*.json
bazel shutdown
