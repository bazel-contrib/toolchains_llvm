#!/usr/bin/env bash
# Check the actual archive on a native runner with no target libc installed.
set -euo pipefail
root="$(mktemp -d)"
trap 'rm -rf "${root}"' EXIT
tar --zstd -xf "${1:?supply a musl sysroot archive}" -C "${root}"
python3 - "${2:-toolchain/musl.json}" "${root}/usr/share/musl.json" <<'PYTHON'
import json
from pathlib import Path
import sys

expected, actual = [json.loads(Path(p).read_bytes()) for p in sys.argv[1:]]
expected.pop("archives", None)
if expected != actual:
    sys.exit("Archive does not match the musl patch manifest")
PYTHON
cd "${root}"
test ! -e usr/include/c++
test ! -e usr/lib/libc++.a
test -x usr/lib/libc.so
arch="$(uname -m)"
cat >smoke.c <<'EOF'
#include <assert.h>
#include <iconv.h>
#include <linux/version.h>
#include <net/if.h>
#include <regex.h>
#include <stdlib.h>

static int compare(const void *a, const void *b) {
    return *(const int *)a - *(const int *)b;
}

int main(void) {
    int values[] = {3, 1, 2};
    qsort(values, 3, sizeof(int), compare);
    assert(values[0] == 1 && values[2] == 3);
    regex_t re;
    assert(regcomp(&re, "mu.*l", REG_EXTENDED) == 0);
    assert(regexec(&re, "musl", 0, NULL, 0) == 0);
    regfree(&re);
    iconv_t cd = iconv_open("UTF-8", "GB18030");
    assert(cd != (iconv_t)-1);
    assert(iconv_close(cd) == 0);
    struct if_nameindex *interfaces = if_nameindex();
    assert(interfaces);
    if_freenameindex(interfaces);
    return 0;
}
EOF

# Only use the host compiler and its builtins. Supply all C headers, startup
# objects and the C library from the unpacked sysroot.
flags=(-nostdinc -isystem usr/include -nostdlib -no-pie usr/lib/crt1.o usr/lib/crti.o smoke.c -Lusr/lib)
gcc "${flags[@]}" -static -lc -lgcc usr/lib/crtn.o -o static
if readelf -l static | grep INTERP || readelf -d static | grep NEEDED; then
  exit 1
fi
./static
gcc "${flags[@]}" "-Wl,--dynamic-linker=/lib/ld-musl-${arch}.so.1" -lc -lgcc usr/lib/crtn.o -o dynamic
readelf -d dynamic | grep -F 'Shared library: [libc.so]'
usr/lib/libc.so ./dynamic
