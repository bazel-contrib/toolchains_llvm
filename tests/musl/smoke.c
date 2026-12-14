#include <stdio.h>
#include <stdlib.h>

int musl_c_check(void) {
  char *end;
  return strtol("42", &end, 10) == 42 && *end == '\0' &&
         snprintf(NULL, 0, "%s", "musl") == 4;
}
