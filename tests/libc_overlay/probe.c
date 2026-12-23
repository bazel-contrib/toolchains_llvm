// Copyright 2026 The Bazel Authors.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

#include <gnu/libc-version.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

#if __GLIBC__ != 2 || __GLIBC_MINOR__ != 36
#error "Expected the packaged glibc 2.36 headers"
#endif

int main(void) {
  if (strcmp(gnu_get_libc_version(), "2.36") != 0)
    return 1;
  // Keep all three calls observable. The test also checks their ELF symbols.
  FILE *file = fopen("/dev/null", "r");
  if (!file || fclose(file) || strlen("Hello") != 5 || round(1.5) != 2.0)
    return 1;
  puts("Hello World!");
  return 0;
}
