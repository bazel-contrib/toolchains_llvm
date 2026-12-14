module;
#include <string>

export module musl_runtime_probe;

export int answer() {
  return std::string("target runtime").size() == 14 ? 42 : 0;
}
