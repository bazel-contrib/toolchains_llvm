#include <array>
#include <cstdlib>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>

extern "C" int c_sum(int, int);

int main(int argc, char** argv) {
  if (argc != 4) {
    std::cout << "usage: payload <integer> <integer> <exit-code>\n";
    return 64;
  }
  try {
    std::vector<int> values{std::stoi(argv[1]), std::stoi(argv[2])};
    int status = std::stoi(argv[3]);
    if (status < 0 || status > 255) throw std::out_of_range("exit-code");
    const std::array<int, 2> pair{values[0], values[1]};
    try {
      throw std::runtime_error("exception=ok");
    } catch (const std::runtime_error& error) {
      std::cout << "sum=" << c_sum(pair[0], pair[1]) << " " << error.what() << '\n';
    }
    return status;
  } catch (const std::exception&) {
    std::cout << "invalid arguments\n";
    return 64;
  }
}
