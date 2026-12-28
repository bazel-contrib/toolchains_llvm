#include <cstdio>
#include <locale>
#include <stdexcept>
#include <string>
#include <vector>

#if !defined(__clang__) || !defined(_LIBCPP_VERSION) || defined(__GLIBCXX__)
#error "Expected Clang and libc++"
#endif
#ifdef EXPECT_GLIBC_MINOR
static_assert(__GLIBC__ == 2 && __GLIBC_MINOR__ == EXPECT_GLIBC_MINOR);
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
  // Pull in string and locale archive members that can require glibc
  // 2.38's __isoc23_strtol and __isoc23_sscanf on newer build hosts.
  if (std::stoi("42") != 42 || std::locale::classic().name() != "C") return 1;
  const std::vector<int> values{1, 2, 3};
  try {
    (void)values.at(values.size());
  } catch (const std::out_of_range &) {
    std::puts("libc++ exception caught");
    return 0;
  }
  return 1;
}
