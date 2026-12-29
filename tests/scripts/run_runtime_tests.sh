#!/bin/bash
# Verify a locally produced archive, even when its catalogue points at a release URL.
set -euo pipefail
catalog="$(realpath "${1:?supply the generated runtime JSON}")"
package="${2:?supply the hermetic-LLVM compiler package X.Y.Z.R}"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
bazel="${BAZEL:-bazel}"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
mkdir -p "${tmp}/consumer" "${tmp}/profiles"
cp "${root}"/tests/runtime/{BUILD.bazel,MODULE.bazel,*.cc,numbers.cppm} "${tmp}/consumer/"
cd "${tmp}/consumer"

arch="$(uname -m)"
target="linux-${arch}"
sed -i "s/tc_runtime_linux_x86_64/tc_runtime_${target//-/_}/" MODULE.bazel
pin="$(jq -ce --arg key "${target}" '.target_runtimes[$key]' "${catalog}")"
glibc="$(jq -r '.glibc_version // empty' <<<"${pin}")"
profile="$(jq -r '.profile' <<<"${pin}")"
triple="$(jq -er '.triple' <<<"${pin}")"
expected="$(jq -r '.version | split(".") | map(tonumber) | .[0]*10000 + .[1]*100 + .[2]' <<<"${pin}")"
archive="${catalog%.json}.tar.zst"
digest="$(jq -er '.sha256' <<<"${pin}")"
echo "${digest}  ${archive}" | sha256sum --check
jq --arg url "file://${archive}" '.target_runtimes[].url = $url' "${catalog}" >runtime.json
# An inactive variant must not fetch its own archive, even on a cold cache.
jq '.target_runtimes[] |= (.url = "file:///missing.tar.zst" | .sha256 = ("0" * 64) | .profile = "asan" | del(.asan_ubsan, .fat_lto))' runtime.json >unused.json

if [[ ${profile} != base ]]; then
  # Register the real archive through a base catalogue. Neither the base
  # package nor other inactive variants may be fetched by this build.
  # Mixed ASan+UBSan must select ASan even with a standalone UBSan
  # catalogue present. Point the latter at a nonexistent archive.
  jq '.target_runtimes[].profile = "ubsan"' unused.json >unused-ubsan.json
  jq --arg profile "${profile}" '
    .target_runtimes[].profile = "base" |
    .sanitizer_catalogs = {($profile): "runtime.json"} |
    if $profile == "asan" then .sanitizer_catalogs.ubsan = "unused-ubsan.json" else . end
  ' unused.json >base.json
  sed -i '0,/runtime_catalog = "\/\/:runtime.json"/s//runtime_catalog = "\/\/:base.json"/' MODULE.bazel
  if [[ ${glibc} == 2.39 ]]; then
    # Exercise inline release profiles on one baseline and sibling files on the other.
    sed -i '/runtime_catalog = "\/\/:base.json"/a\    runtime_variant = "glibc-2.39",' MODULE.bazel
  fi
fi

if [[ ${triple} == *-musl ]]; then
  # Use the same verified C sysroot as the producer, without its bundled C++.
  PYTHONPATH="${root}/utils" python3 - "${arch}" "${DISTDIR:-${tmp}}" <<'PY'
from pathlib import Path
import sys
from build_runtime import download, musl_sysroot

musl_sysroot(sys.argv[1], Path("../sysroot"), lambda url, sha: download(url, sha, Path(sys.argv[2])))
PY
  touch ../sysroot/WORKSPACE
  echo 'filegroup(name="sysroot", srcs=["."], visibility=["//visibility:public"])' >../sysroot/BUILD.bazel
  chmod +x ../sysroot/usr/lib/libc.so
  sed "s/@TRIPLE@/${triple}/g; s/@TARGET@/${target}/g" "${root}/tests/runtime/musl.MODULE.bazel" >MODULE.bazel
fi

export BAZEL_DO_NOT_DETECT_CPP_TOOLCHAIN=1
args=(
  --override_module="toolchains_llvm=${root}"
  --repo_env="LLVM_VERSION=${package}"
  --repository_cache="${tmp}/cache"
  --repo_contents_cache=
  --repositories_without_autoloads=cc_compatibility_proxy
  --features=layering_check
  --copt="-DEXPECTED_LIBCPP=${expected}"
  -c opt
  --noshow_progress
)
if [[ -n ${glibc} ]]; then
  args+=("--copt=-DEXPECT_GLIBC_MINOR=${glibc#2.}")
fi
runtime_args=(--cxxopt=-H "--linkopt=-Wl,-t")
if [[ ${profile} == base ]]; then
  runtime_args+=(--features=thin_lto --ltobackendopt=-Wno-unused-command-line-argument)
else
  runtime_args+=("--features=${profile}" "--copt=-DEXPECT_${profile^^}")
fi

build() {
  if ! "${build_cmd[@]}" "$@" >"${tmp}/build.log" 2>&1; then
    tail -60 "${tmp}/build.log"
    return 1
  fi
}

build_and_run() {
  build "${runtime_args[@]}" "$@" //:runtime
  grep -E '_runtime_linux_.*include/c\+\+/v1/vector$' "${tmp}/build.log"
  for lib in libc++.a libc++abi.a libunwind.a; do
    grep -F "/${lib}" "${tmp}/build.log" | grep -F '_runtime_linux_' | sed -n '1p'
  done
  if grep -E '/usr/(local/)?include/c\+\+|/usr/lib/.*lib(std)?c\+\+' "${tmp}/build.log" ||
    readelf -d bazel-bin/runtime | grep -E 'NEEDED.*lib((std)?c\+\+|unwind)'; then
    echo "Unexpected host C++ runtime" >&2
    return 1
  fi
  LLVM_PROFILE_FILE="${tmp}/profiles/%m.profraw" bazel-bin/runtime
  if [[ -n ${glibc} ]]; then
    local highest
    highest="$(readelf --version-info bazel-bin/runtime | grep -oE 'GLIBC_[0-9.]*[0-9]' | sort -V | tail -1)"
    echo "Highest glibc requirement: ${highest} (target ${glibc})"
    printf '%s\n' "${highest#GLIBC_}" "${glibc}" | sort -V -C
    if [[ ${profile} == base ]]; then
      # Exercise the older deployment loader too, independently of the host.
      local roots=("${tmp}/${pass}"/external/*+tc_glibc_"${arch}_${glibc//./_}"/sysroot)
      local lib="${roots[0]}/lib/${arch}-linux-gnu"
      local loaders=("${lib}"/ld-linux-*.so.*)
      LLVM_PROFILE_FILE="${tmp}/profiles/%m.profraw" "${loaders[0]}" \
        --library-path "${lib}:${roots[0]}/usr/lib/${arch}-linux-gnu" bazel-bin/runtime
    fi
  fi
}

expect_diagnostic() {
  if UBSAN_OPTIONS=halt_on_error=1 ASAN_OPTIONS=halt_on_error=1 bazel-bin/sanitizer_errors "$1" >"${tmp}/diagnostic" 2>&1; then
    echo "Expected the sanitizer to stop on $1" >&2
    exit 1
  fi
  grep -F "$2" "${tmp}/diagnostic" || {
    cat "${tmp}/diagnostic" >&2
    exit 1
  }
}

check_ubsan() {
  local flags=(--cxxopt=-fsanitize=vptr --linkopt=-fsanitize=vptr)
  if [[ ${profile} == asan ]]; then
    flags+=(--features=ubsan)
  fi
  build "${runtime_args[@]}" "${flags[@]}" //:sanitizer_errors
  grep -F '/libclang_rt.ubsan_standalone_cxx.a' "${tmp}/build.log" | grep -F '_runtime_linux_' | sed -n '1p'
  expect_diagnostic overflow 'runtime error: signed integer overflow'
  expect_diagnostic vptr 'runtime error: downcast of address'
  if [[ ${profile} == asan ]]; then
    expect_diagnostic heap 'AddressSanitizer: heap-buffer-overflow'
  fi
}

check_musl() {
  local mode="$1" target
  local flags=(--experimental_cpp_modules "--linkopt=-Wl,-t")
  if [[ ${mode} == static ]]; then
    flags+=(--features=fully_static_link)
  fi
  build "${flags[@]}" //:runtime //:modules
  for lib in libc++.a libc++abi.a libunwind.a; do
    grep -F "/${lib}" "${tmp}/build.log" | grep -F '_runtime_linux_' | sed -n '1p'
  done
  for target in bazel-bin/runtime bazel-bin/modules; do
    if [[ ${mode} == static ]]; then
      if readelf -l "${target}" | grep INTERP || readelf -d "${target}" | grep NEEDED; then
        echo "Expected a statically linked musl executable" >&2
        exit 1
      fi
      "${target}"
    else
      readelf -l "${target}" | grep -F "/lib/ld-musl-${arch}.so.1"
      # The Linux runner uses glibc. Invoke the SDK's musl loader directly.
      ../sysroot/usr/lib/libc.so "${target}"
    fi
  done
}

check_module_cache() {
  local cache_std=$1
  local flags=(--experimental_cpp_modules)
  if [[ ${cache_std} == true ]]; then
    flags+=(--features=test_cache_std)
  fi
  local log="${tmp}/${pass}-${cache_std}.json"
  build "${flags[@]}" --disk_cache="${tmp}/disk-${cache_std}" --execution_log_json_file="${log}" //:modules
  bazel-bin/modules
  # Exercise a real consumer PCM. On a fresh runner only the two provided
  # PCMs should need compilation, unless caching them was explicitly enabled.
  jq -es --argjson cache "${cache_std}" --arg pass "${pass}" '
    [ .[] | select(.mnemonic == "CppCompile") |
      . as $action | .listedOutputs[] | select(endswith(".pcm")) |
      {name: split("/")[-1], cached: $action.cacheHit, cacheable: $action.cacheable}
    ] | sort_by(.name) |
    map(.name) == ["numbers.pcm", "std.compat.pcm", "std.pcm"] and
    all(.[]; .cacheable == (.name == "numbers.pcm" or $cache) and
      .cached == (.cacheable and $pass == "offline"))
  ' "${log}"
}

for pass in warm offline; do
  download=()
  if [[ ${pass} == offline ]]; then
    download=(--repository_disable_download --lockfile_mode=error)
    # Make a direct file read impossible. Only the SHA-addressed cache can work.
    jq '.target_runtimes[].url = "https://example.invalid/unavailable.tar.zst"' "${catalog}" >runtime.json
  elif [[ -n ${DISTDIR:-} ]]; then
    download=(--distdir="${DISTDIR}")
  fi
  if [[ ${profile} != base && ${glibc} == 2.39 ]]; then
    # Recreate the inline pin after the offline pass changes the active URL.
    jq -s --arg profile "${profile}" '
      (.[0].target_runtimes | map_values(.profile = "base")) as $base |
      {base: $base, ($profile): .[1].target_runtimes} +
        (if $profile == "asan" then {ubsan: .[2].target_runtimes} else {} end) |
      {schema_version: 3, variants: {"glibc-2.39": .}}
    ' unused.json runtime.json unused-ubsan.json >base.json
  fi
  startup=("${bazel}" --batch --output_user_root="${tmp}/user" --output_base="${tmp}/${pass}")
  build_cmd=("${startup[@]}" build "${args[@]}" "${download[@]}")
  if jq -e '.fat_lto == true' <<<"${pin}" >/dev/null; then
    # Exercise the same package with native linking and full LTO on both ABIs.
    link_flags=()
    if [[ ${triple} == *-musl ]]; then
      link_flags+=(--features=fully_static_link)
    fi
    for link in -fat_lto_link fat_lto_link; do
      build --features=fat_lto_objects "--features=${link}" "${link_flags[@]}" //:runtime
      bazel-bin/runtime
    done
  fi
  if [[ ${triple} == *-musl ]]; then
    check_musl dynamic
    check_musl static
  elif [[ ${profile} == base ]]; then
    build_and_run --fdo_instrument="${tmp}/profiles"
    profdata=("${tmp}/${pass}"/external/*+tc_llvm/bin/llvm-profdata)
    "${profdata[0]}" merge -o "${tmp}/train.profdata" "${tmp}"/profiles/*.profraw
    build_and_run --fdo_optimize="${tmp}/train.profdata"
    mv "${tmp}/profiles" "${tmp}/${pass}-profiles"
    mkdir "${tmp}/profiles"
    # Exercise the static archives inside a shared library and catch its
    # exception in the executable. A non-PIC archive can pass the CLI tests.
    build //:shared_runtime_test
    readelf -d bazel-bin/shared_runtime_test | grep -E 'NEEDED.*libexceptions\.so'
    bazel-bin/shared_runtime_test
    check_module_cache false
    check_module_cache true
    build --experimental_cpp_modules --features=test_runtime --extra_toolchains=@variant//:all //:variant_numbers
    build --experimental_cpp_modules --extra_toolchains=@explicit//:all //:explicit_numbers
    if [[ ${pass} == warm ]]; then
      # Same CPU, different OS. Neither alias may select Linux interfaces.
      for module in std std_compat; do
        if "${build_cmd[@]}" --nobuild --experimental_cpp_modules "--platforms=@toolchains_llvm//platforms:darwin-${target#linux-}" \
          "@tc//:${module}" >"${tmp}/darwin.log" 2>&1; then
          echo "Linux libc++ module available on Darwin" >&2
          exit 1
        fi
        grep -Fq 'No libc++ modules for the selected target platform' "${tmp}/darwin.log" || {
          cat "${tmp}/darwin.log"
          exit 1
        }
      done
    fi
  else
    build_and_run
    # Legacy ASan pins still need their normal consumer and fuzzer checks.
    if [[ ${profile} == ubsan ]] || jq -e '.asan_ubsan == true' <<<"${pin}" >/dev/null; then
      check_ubsan
    fi
    if [[ ${profile} == asan ]]; then
      build "${runtime_args[@]}" //:fuzzer
      grep -F '/libclang_rt.fuzzer.a' "${tmp}/build.log" | grep -F '_runtime_linux_' | sed -n '1p'
      bazel-bin/fuzzer -runs=1
    fi
  fi
  if [[ ${pass} == offline ]]; then
    # No network or local archive URL. Reuse the original bytes by digest.
    "${startup[@]}" run "${args[@]}" "${download[@]}" "${runtime_args[@]}" @tc//:export_runtime -- --output=dist
    cmp "${archive}" dist/*.tar.zst
    jq -se 'length == 2 and .[0] == .[1]' runtime.json dist/*.json
  fi
done

if [[ ${profile} == base && ${triple} != *-musl ]]; then
  # Reuse the previously downloaded roots as filesystem paths. They still
  # have runtime metadata, but cannot provide :std or :std_compat labels.
  compiler=("${tmp}/warm"/external/*+tc_llvm)
  runtime=("${tmp}/warm"/external/*+tc_runtime_"${target//-/_}")
  cat >>MODULE.bazel <<EOF
llvm.toolchain(name = "local_tc", llvm_version = "${package%.*}", cxx_standard = {"": "c++23"})
llvm.toolchain_root(name = "local_tc", path = "${compiler[0]}")
llvm.target_toolchain_root(name = "local_tc", path = "${runtime[0]}")
use_repo(llvm, "local_tc")
EOF
  build --lockfile_mode=update --extra_toolchains=@local_tc//:all --copt=-UEXPECT_GLIBC_MINOR --cxxopt=-H //:runtime
  grep -F "${runtime[0]}/include/c++/v1/vector" "${tmp}/build.log"
  bazel-bin/runtime
fi
