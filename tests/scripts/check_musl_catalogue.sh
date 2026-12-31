#!/usr/bin/env bash
# Exercise the public selector against the released LLVM C++ runtime.
set -euo pipefail
root="$(pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
arch="$(uname -m)"
version="$(python3 -c 'import json; print(json.load(open("toolchain/musl.json"))["musl_version"])')"
cp tests/runtime/{BUILD.bazel,main.cc} "${tmp}/"
cd "${tmp}"
cat >MODULE.bazel <<EOF
module(name = "musl_sysroot_test")
bazel_dep(name = "toolchains_llvm", version = "0.0.0")
bazel_dep(name = "rules_cc", version = "0.2.31")
llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(
    name = "tc",
    llvm_source = "hermetic",
    llvm_version = "23.1.8",
    musl_version = "${version}",
    cxx_standard = {"": "c++23"},
)
use_repo(llvm, "tc", "tc_musl_${arch}")
register_toolchains("@tc//:all")
EOF
export BAZEL_DO_NOT_DETECT_CPP_TOOLCHAIN=1
args=(--override_module="toolchains_llvm=${root}" --noshow_progress --copt=-DEXPECTED_LIBCPP=230108 -c opt)
bazel build "${args[@]}" //:runtime
external="$(bazel info --override_module="toolchains_llvm=${root}" output_base)/external"
loader=("${external}"/*+tc_musl_"${arch}"/sysroot/usr/lib/libc.so)
test "${#loader[@]}" = 1
# Check the consumer fetched the same patch set as the runtime producer.
PYTHONPATH="${root}/utils" python3 - "${arch}" "${loader[0]}" <<'PYTHON'
from pathlib import Path
import sys
from build_runtime import download, musl_sysroot

root = musl_sysroot(sys.argv[1], Path("producer"), lambda url, sha: download(url, sha, Path.cwd()))
if (root / "usr/lib/libc.so").read_bytes() != Path(sys.argv[2]).read_bytes():
    sys.exit("Bazel and the runtime producer selected different musl libraries")
PYTHON
readelf -l bazel-bin/runtime | grep -F "/lib/ld-musl-${arch}.so.1"
"${loader[0]}" bazel-bin/runtime
bazel build "${args[@]}" --features=fully_static_link //:runtime
if readelf -l bazel-bin/runtime | grep INTERP || readelf -d bazel-bin/runtime | grep NEEDED; then
  exit 1
fi
bazel-bin/runtime
