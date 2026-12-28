import numbers;
import std.compat;

int main() {
  const std::string message = std::to_string(total());
  ::puts(message.c_str());
  return message != "42";
}
