#include <iostream>
#include <numeric>
#include <stdexcept>
#include <string>
#include <vector>

#if defined(TOOLCHAINS_LLVM_EXPECT_MUSL_CONFIG) && \
    !defined(TOOLCHAINS_LLVM_MUSL_TARGET_CONFIG)
#error "The separate target runtime's __config_site must be a compiler input"
#endif

extern "C" int musl_c_check(void);

int main() {
  const std::vector<int> numbers{10, 12, 20};
  if (!musl_c_check() ||
      std::accumulate(numbers.begin(), numbers.end(), 0) != 42) {
    return 1;
  }
  try {
    throw std::runtime_error("musl exceptions work");
  } catch (const std::exception &error) {
    if (std::string(error.what()) != "musl exceptions work") {
      return 2;
    }
  }
  std::cout << "C/C++ and exception checks passed\n";
}
