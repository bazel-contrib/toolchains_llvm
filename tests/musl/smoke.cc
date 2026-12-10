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

namespace {
int parse_integer(const char *value) {
  std::size_t consumed;
  const int result = std::stoi(value, &consumed);
  if (value[consumed] != '\0') {
    throw std::invalid_argument("trailing characters");
  }
  return result;
}
}  // namespace

int main(int argc, char **argv) {
  int left = 0;
  int right = 0;
  int exit_code = 0;
  if (argc != 1) {
    try {
      if (argc != 4) {
        throw std::invalid_argument("argument count");
      }
      left = parse_integer(argv[1]);
      right = parse_integer(argv[2]);
      exit_code = parse_integer(argv[3]);
      if (exit_code < 0 || exit_code > 255) {
        throw std::invalid_argument("exit code");
      }
    } catch (const std::exception &) {
      std::cerr << "usage: smoke <integer> <integer> <exit-code:0..255>\n";
      return 64;
    }
  }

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
  if (argc == 4) {
    std::cout << "sum=" << static_cast<long long>(left) + right << '\n';
  }
  return exit_code;
}
