#include <system_error>

void throw_system_error();

int main() {
  try {
    throw_system_error();
  } catch (const std::system_error &error) {
    return error.code() == std::errc::invalid_argument ? 0 : 1;
  }
  return 1;
}
