#include "generated.h"

static_assert(DARWIN_GENERATED_SUM == 42, "Darwin generator output was not copied back");

int main() { return DARWIN_GENERATED_SUM == 42 ? 0 : 1; }
