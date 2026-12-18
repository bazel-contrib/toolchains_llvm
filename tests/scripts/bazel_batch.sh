#!/usr/bin/env bash
set -euo pipefail
# --version is a client-only option and must precede all startup options.
if [[ $# == 1 && $1 == --version ]]; then
  exec "${BAZELISK_BINARY:?Source tests/scripts/bazel.sh first}" --version
fi
startup=(--batch --host_jvm_args="-Xmx${BAZEL_JVM_HEAP_MB:-1024}m")
if [[ -n ${TEST_BAZEL_OUTPUT_ROOT:-} ]]; then
  startup+=(--output_user_root="${TEST_BAZEL_OUTPUT_ROOT}")
fi
exec "${BAZELISK_BINARY:?Source tests/scripts/bazel.sh first}" "${startup[@]}" "$@"
