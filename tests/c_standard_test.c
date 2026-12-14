// Copyright 2026 The Bazel Authors.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// @llvm_toolchain sets c_standard = gnu11 and, through conly_flags, the
// __STDC_VERSION__ that gnu11 gives. Toolchains that set neither keep the
// compiler's default, so the test passes there.
#ifndef TOOLCHAINS_LLVM_EXPECTED_STDC_VERSION
#define TOOLCHAINS_LLVM_EXPECTED_STDC_VERSION __STDC_VERSION__
#endif

int main(void) {
  return __STDC_VERSION__ == TOOLCHAINS_LLVM_EXPECTED_STDC_VERSION ? 0 : 1;
}
