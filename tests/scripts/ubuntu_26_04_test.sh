#!/bin/bash
# Copyright 2020 The Bazel Authors.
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

set -euo pipefail

images=(
  "ubuntu:26.04"
)

# LLVM 19's packaged linker needs libxml2.so.2, which Ubuntu 26.04 no longer
# supplies. Exercise the current LLVM 23 release line without importing old
# distribution packages or substituting a system linker.
LLVM_VERSION="latest:>=23,<24"

git_root=$(git rev-parse --show-toplevel)
readonly git_root

for image in "${images[@]}"; do
  docker pull "${image}"
  docker run --rm --entrypoint=/bin/bash --env BAZEL_BATCH=1 --volume="${git_root}:/src:ro" "${image}" -c """
set -exuo pipefail

# Common setup
export DEBIAN_FRONTEND=noninteractive
apt-get -qq update
apt-get -qq -y install ca-certificates curl libatomic1 libtinfo6 libxml2-16 zlib1g-dev >/dev/null
# The above command gives some verbose output that can not be silenced easily.
# https://bugs.debian.org/cgi-bin/bugreport.cgi?bug=288778

# Run tests
cd /src
export WASM_LLVM_VERSION='${LLVM_VERSION}'
tests/scripts/run_tests.sh -O -v '${LLVM_VERSION}'
"""
done
