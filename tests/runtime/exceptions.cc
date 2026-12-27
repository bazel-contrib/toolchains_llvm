#include <system_error>

void throw_system_error() {
  throw std::system_error(std::make_error_code(std::errc::invalid_argument));
}
