#include <cstdio>
#include <stdexcept>
#include <vector>

#if !defined(__clang__) || !defined(_LIBCPP_VERSION) || defined(__GLIBCXX__)
#error "Expected Clang and libc++"
#endif
static_assert(_LIBCPP_ABI_VERSION == 1);
static_assert(_LIBCPP_VERSION == EXPECTED_LIBCPP);
static_assert(__cplusplus >= 202302L);

#if defined(EXPECT_ASAN) && !__has_feature(address_sanitizer)
#error "Expected AddressSanitizer instrumentation"
#elif defined(EXPECT_MSAN) && !__has_feature(memory_sanitizer)
#error "Expected MemorySanitizer instrumentation"
#elif defined(EXPECT_TSAN) && !__has_feature(thread_sanitizer)
#error "Expected ThreadSanitizer instrumentation"
#endif

#ifdef EXPECT_RTSAN
#include <sanitizer/rtsan_interface.h>
#if !__has_feature(realtime_sanitizer)
#error "Expected RealtimeSanitizer instrumentation"
#endif
int safe_value() [[clang::nonblocking]] { return 42; }
#endif

int main() {
#ifdef EXPECT_RTSAN
  if (safe_value() != 42) return 1;
#endif
  const std::vector<int> values{1, 2, 3};
  try {
    (void)values.at(values.size());
  } catch (const std::out_of_range &) {
    std::puts("libc++ exception caught");
    return 0;
  }
  return 1;
}
