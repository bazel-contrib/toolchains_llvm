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

#include <iostream>
#include <stdexcept>
#include <vector>

static_assert(_LIBCPP_ABI_VERSION == 2);
#ifndef _LIBCPP_ABI_VECTOR_LAYOUT_SIZE_BASED
#error "Expected the size-based vector layout in the LLVM 23 ABI v2 headers"
#endif

int main() {
  // Exercise the new vector layout and out-of-line symbols from the runtime.
  std::vector<int> values{1, 2};
  values.reserve(10);
  values.push_back(3);
  if (values.size() != 3 || values.capacity() < 10 || values.back() != 3)
    return 1;
  try {
    (void)values.at(values.size());
  } catch (const std::out_of_range& e) {
    std::cout << e.what() << '\n';
    return 0;
  }
  return 1;
}
