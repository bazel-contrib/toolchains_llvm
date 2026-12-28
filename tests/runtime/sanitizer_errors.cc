// Run each deliberate error in a separate process. The smoke test checks
// the diagnostic as well as the exit status.
#include <climits>

struct Base {
  virtual ~Base() = default;
};
struct Derived : Base {};

[[gnu::noinline]] Derived* downcast(Base* value) { return static_cast<Derived*>(value); }

// Hide the allocation size from the bounds check so ASan reports the read.
[[gnu::noinline]] int read_element(int* buffer, int index) { return buffer[index]; }

int main(int argc, char** argv) {
  if (argc != 2) return 1;
  switch (argv[1][0]) {
    case 'o': {
      volatile int limit = INT_MAX;
      volatile int result = limit + argc;
      (void)result;
      break;
    }
    case 'v': {
      Base base;
      Derived* volatile result = downcast(&base);
      (void)result;
      break;
    }
    case 'h': {
      auto* buffer = new int[argc];
      volatile int result = read_element(buffer, argc);
      (void)result;
      delete[] buffer;
      break;
    }
  }
}
