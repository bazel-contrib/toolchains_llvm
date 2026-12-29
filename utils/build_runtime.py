# Copyright 2026 The Bazel Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Produce an independently pinned Linux or Darwin runtime and Bazel catalogue."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import tarfile
import tempfile
import urllib.error
import urllib.request

from update_distributions import LLVM_RELEASES_URL, SHA256_RE, fetch_json, github_token, load_jsonc

ROOT = Path(__file__).resolve().parents[1]
ARCHES = {"x86_64": ("X64", "amd64"), "aarch64": ("ARM64", "arm64")}
# musl 1.2.6 and Linux UAPI headers. Exclude the SDK's bundled C++ stack
# from both the native runtime build and the consumer's sysroot.
MUSL_SYSROOTS = {
    "x86_64": "8aa1f94d3aaf71375d3fc3e26e4b63664c298b67fc8eb20a0cdf80b4f0cad679",
    "aarch64": "74712f97decb10adb6b68da22661fc2fab040d0f2456c92867d9777ba1d35d32",
}
CXX = ("libc++.a", "libc++abi.a", "libunwind.a")
MODULES = "share/libc++/v1"
CRT = ("clang_rt.crtbegin.o", "clang_rt.crtend.o", "libclang_rt.builtins.a", "libclang_rt.profile.a")
SANITIZERS = {
    "base": (),
    # ASan includes the common UBSan handlers. Clang also links the separate
    # C++ handlers when a mixed build requests vptr instrumentation.
    "asan": ("asan", "asan_cxx", "asan_static", "asan-preinit", "fuzzer", "fuzzer_no_main",
             "ubsan_standalone_cxx"),
    "msan": ("msan", "msan_cxx"),
    "rtsan": ("rtsan",),
    "tsan": ("tsan", "tsan_cxx"),
    "lsan": ("lsan",),
    "ubsan": ("ubsan_standalone", "ubsan_standalone_cxx", "ubsan_loop_detect"),
}
LICENSES = ("llvm", "libcxx", "libcxxabi", "libunwind", "compiler-rt", "libc")
SOURCE_DIRS = ("cmake", "runtimes", "llvm/cmake", "llvm/include", "llvm/utils/llvm-lit",
               "third-party", "libcxx", "libcxxabi", "libunwind", "compiler-rt", "libc")


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def download(url, digest, directory):
    """Only use an existing input after repeating the checksum check."""
    if not SHA256_RE.fullmatch(digest):
        raise ValueError("missing or invalid SHA-256 for " + url)
    path = directory / url.rsplit("/", 1)[1]
    if path.exists():
        if sha256(path) != digest:
            raise ValueError("SHA-256 mismatch for " + str(path))
        return path
    with tempfile.TemporaryDirectory(dir=directory) as temp:
        pending = Path(temp) / path.name
        with urllib.request.urlopen(url, timeout=120) as src, pending.open("wb") as dst:
            shutil.copyfileobj(src, dst)
        if sha256(pending) != digest:
            raise ValueError("SHA-256 mismatch for " + url)
        os.link(pending, path)
    return path


def source_digest(version, filename):
    release = fetch_json(LLVM_RELEASES_URL + "/tags/llvmorg-" + version, github_token())
    for asset in release["assets"]:
        if asset["name"] == filename and asset.get("digest"):
            return asset["digest"].removeprefix("sha256:")
    raise ValueError(f"no release digest for {filename}, supply a verified source SHA-256")


DARWIN = "aarch64-apple-darwin"


def runtime_files(version, triple, profile):
    if triple == DARWIN:
        directory = f"lib/clang/{version.split('.')[0]}/lib/darwin/"
        return ["lib/libLTO.dylib", directory + "libclang_rt.osx.a", directory + "libclang_rt.profile_osx.a",
                *[directory + f"libclang_rt.{san}_osx_dynamic.dylib" for san in ("asan", "lsan", "tsan", "ubsan")],
                *[directory + f"libclang_rt.{name}_osx.a" for name in ("fuzzer", "fuzzer_no_main")]]
    lib = f"lib/{triple}/"
    resources = f"lib/clang/{version.split('.')[0]}/lib/{triple}/"
    files = [lib + name for name in CXX]
    files += [resources + name for name in CRT]
    files += [resources + "libclang_rt." + name + ".a" for name in SANITIZERS[profile]]
    return files + [
        f"include/{triple}/c++/v1/__config_site", "include/c++/v1/__config", "include/c++/v1/vector",
        f"{MODULES}/std.cppm", f"{MODULES}/std.compat.cppm",
    ]


def repack(archive, prefix, dest, files, *, include_cxx=True):
    # LLVM zstd releases can require a 1 GiB window. Stream a small subset
    # directly to staging, without unpacking a multi-gigabyte compiler.
    decompress = ["xz", "-dc"] if archive.suffix == ".xz" else ["zstd", "-dc", "--long=30"]
    with archive.open("rb") as src, subprocess.Popen(
        decompress, stdin=src, stdout=subprocess.PIPE
    ) as proc:
        with tarfile.open(fileobj=proc.stdout, mode="r|") as tar:
            for member in tar:
                name = member.name.removeprefix(prefix + "/")
                if name == member.name or not (
                    (include_cxx and name.startswith("include/c++/v1/")) or name in files or
                    (include_cxx and name.startswith(MODULES + "/") and name.endswith(".inc")) or
                    (name.endswith(".a.syms") and name.removesuffix(".syms") in files)
                ):
                    continue
                if member.isdir():
                    continue
                if not member.isfile() or ".." in Path(name).parts:
                    raise ValueError("invalid runtime member " + name)
                out = dest / name
                out.parent.mkdir(parents=True, exist_ok=True)
                with tar.extractfile(member) as inp, out.open("xb") as dst:
                    shutil.copyfileobj(inp, dst)
        # Consume tar padding before waiting for the decompressor.
        while proc.stdout.read(65536):
            pass
        if proc.wait():
            raise ValueError("LLVM archive extraction failed")


def glibc_sysroot(arch, version, dest, fetch):
    pins = json.loads((ROOT / "toolchain/glibc_packages.json").read_text())
    dest.mkdir()
    for package in pins[version][arch]:
        primary, snapshot = package["urls"]
        try:
            archive = fetch(primary, package["sha256"])
        except urllib.error.URLError:
            archive = fetch(snapshot, package["sha256"])
        # Extract the payload only. Never run maintainer scripts.
        subprocess.run(["dpkg-deb", "--extract", archive, dest], check=True)
    # Match Bazel's tar extraction. Debian's absolute loader link would
    # otherwise resolve against the producer's libc instead of the target's.
    for path in dest.rglob("*"):
        if path.is_symlink() and path.readlink().is_absolute():
            target = dest / path.readlink().relative_to("/")
            path.unlink()
            path.symlink_to(os.path.relpath(target, path.parent))
    for lib in ("lib", "lib64"):
        if (dest / "usr" / lib).exists() and not (dest / lib).exists():
            (dest / lib).symlink_to("usr/" + lib)
    return dest


def musl_sysroot(arch, dest, fetch):
    name = f"musl-sysroot-{arch}-linux-musl"
    url = f"https://registry.npmjs.org/{name}/-/{name}-0.1.2.tgz"
    archive = fetch(url, MUSL_SYSROOTS[arch])
    dest.mkdir()
    subprocess.run(["tar", "-xf", archive, "-C", dest, "--strip-components=1",
                    "--exclude=package/usr/include/c++", "--exclude=libc++*",
                    "--exclude=libunwind*", "package/usr/include", "package/usr/lib"], check=True)
    return dest


def check_fat_lto(tools, archive):
    """Check every member before advertising both native code and LLVM IR."""
    members = subprocess.check_output([tools / "llvm-ar", "t", archive], text=True).splitlines()
    sections = subprocess.check_output([tools / "llvm-readelf", "-SW", archive], text=True)
    objects = re.split(r"^File: ", sections, flags=re.MULTILINE)[1:]
    if not members or len(objects) != len(members) or any(
        ".llvm.lto " not in obj or ".text" not in obj for obj in objects
    ):
        raise ValueError(f"expected native code and FatLTO bitcode in every member of {archive}")


def build_source(src, compiler, work, triple, profile, jobs, dest, files, sysroot=None, *, fat_lto=False):
    """Build all target libraries together using the pinned execution compiler."""
    if platform.system() != "Linux" or platform.machine() != triple.split("-")[0]:
        raise ValueError("source builds require a native Linux host matching " + triple)
    tools = compiler / "bin"
    stage = work / "install"
    opts = {
        "CMAKE_BUILD_TYPE": "Release",
        # Bazel also links the static runtime into shared libraries, e.g.
        # cc_library dependencies of a dynamically linked cc_test.
        "CMAKE_POSITION_INDEPENDENT_CODE": "ON",
        "CMAKE_C_COMPILER": tools / "clang",
        "CMAKE_CXX_COMPILER": tools / "clang++",
        "CMAKE_ASM_COMPILER": tools / "clang",
        "CMAKE_AR": tools / "llvm-ar",
        "CMAKE_RANLIB": tools / "llvm-ranlib",
        "CMAKE_C_COMPILER_TARGET": triple, "CMAKE_CXX_COMPILER_TARGET": triple,
        "CMAKE_EXE_LINKER_FLAGS": "-fuse-ld=lld", "CMAKE_SHARED_LINKER_FLAGS": "-fuse-ld=lld",
        "CMAKE_C_FLAGS": f"-ffile-prefix-map={work}=.",
        "CMAKE_CXX_FLAGS": f"-ffile-prefix-map={work}=.",
        "CMAKE_INSTALL_PREFIX": stage,
        "LLVM_ENABLE_RUNTIMES": "libunwind;libcxxabi;libcxx;compiler-rt",
        "LLVM_INCLUDE_TESTS": "OFF", "LLVM_ENABLE_PER_TARGET_RUNTIME_DIR": "ON",
        "LIBCXX_ENABLE_SHARED": "OFF", "LIBCXXABI_ENABLE_SHARED": "OFF",
        "LIBCXXABI_USE_LLVM_UNWINDER": "ON", "LIBUNWIND_ENABLE_SHARED": "OFF",
        "COMPILER_RT_DEFAULT_TARGET_ONLY": "ON",
        "COMPILER_RT_BUILD_SANITIZERS": "OFF" if profile == "base" else "ON",
        "COMPILER_RT_BUILD_XRAY": "OFF", "COMPILER_RT_BUILD_LIBFUZZER": "ON" if profile == "asan" else "OFF",
        "COMPILER_RT_BUILD_MEMPROF": "OFF", "COMPILER_RT_BUILD_ORC": "OFF",
    }
    if fat_lto:
        # Keep libunwind, startup objects and compiler-rt native.
        for library in ("LIBCXX", "LIBCXXABI"):
            opts[library + "_ADDITIONAL_COMPILE_FLAGS"] = "-flto=full;-ffat-lto-objects"
    if sysroot:
        opts["CMAKE_SYSROOT"] = sysroot
    if triple.endswith("-musl"):
        opts.update(LLVM_DEFAULT_TARGET_TRIPLE=triple, LLVM_HOST_TRIPLE=triple,
                    CMAKE_TRY_COMPILE_TARGET_TYPE="STATIC_LIBRARY", LIBCXX_HAS_MUSL_LIBC="ON",
                    LIBCXX_USE_COMPILER_RT="ON", LIBCXXABI_USE_COMPILER_RT="ON", LIBUNWIND_USE_COMPILER_RT="ON")
    # Bazel's Python launcher can exclude the script directory from sys.path.
    # LLVM's generate_iwyu_mapping.py imports its sibling libcxx package.
    env = dict(os.environ, PATH=str(tools) + os.pathsep + os.environ["PATH"],
               PYTHONPATH=str(src / "libcxx/utils"), SOURCE_DATE_EPOCH="0")

    def build(name):
        build_dir = work / name
        subprocess.run(["cmake", "-S", src / "runtimes", "-B", build_dir, "-G", "Ninja",
                        *[f"-D{k}={v}" for k, v in opts.items()]], env=env, check=True)
        subprocess.run(["cmake", "--build", build_dir, "--parallel", str(jobs), "--target", "install"],
                       env=env, check=True)

    build("build")
    if fat_lto:
        for library in ("libc++.a", "libc++abi.a"):
            check_fat_lto(tools, stage / "lib" / triple / library)
    cxx = stage
    if profile == "msan":
        # Do not instrument compiler-rt itself. Produce a second C++ stack.
        cxx = work / "instrumented"
        # Minimal Clang has no sanitizer interface headers. Point at only
        # compiler-rt's headers, keeping the first libc++ off the search path.
        for key in ("CMAKE_C_FLAGS", "CMAKE_CXX_FLAGS"):
            opts[key] += f" -isystem {src}/compiler-rt/include"
        opts.update(LLVM_ENABLE_RUNTIMES="libunwind;libcxxabi;libcxx", CMAKE_INSTALL_PREFIX=cxx,
                    LLVM_USE_SANITIZER="MemoryWithOrigins")
        build("build-msan")
        symbols = subprocess.check_output([tools / "llvm-nm", "-u", cxx / "lib" / triple / "libc++.a"])
        if b"__msan_" not in symbols:
            raise ValueError("MSan build produced an uninstrumented libc++")
    for path in ("include/c++", f"include/{triple}/c++", MODULES):
        shutil.copytree(cxx / path, dest / path)
    for name in files:
        if not name.startswith("lib/"):
            continue
        # MSan walks the stack to record origins. Instrumenting the unwinder
        # itself makes that operation recursive, including during C++ throws.
        regular = name.startswith("lib/clang/") or name.endswith("/libunwind.a")
        lib = (stage if regular else cxx) / "lib" / triple
        out = dest / name
        out.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(lib / out.name, out)
        symbols = lib / (out.name + ".syms")
        if symbols.is_file():
            shutil.copyfile(symbols, out.parent / symbols.name)


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")


def pack(root, output):
    """Normalize ordering, timestamps, ownership, permissions and compression."""
    with output.open("xb") as dst, subprocess.Popen(
        ["zstd", "-q", "-19", "-T1", "-c"], stdin=subprocess.PIPE, stdout=dst
    ) as proc:
        with tarfile.open(fileobj=proc.stdin, mode="w|", format=tarfile.GNU_FORMAT) as tar:
            for path in sorted(root.rglob("*")):
                if path.is_file():
                    info = tarfile.TarInfo(path.relative_to(root).as_posix())
                    info.size = path.stat().st_size
                    with path.open("rb") as src:
                        tar.addfile(info, src)
        proc.stdin.close()
        if proc.wait():
            raise ValueError("zstd compression failed")


def stage_release(args, work, version, source_sha256, fetch):
    triple, profile = args.triple, args.profile
    arch = triple.split("-")[0]
    work.mkdir()
    src_name = f"llvm-project-{version}.src.tar.xz"
    src_tar = fetch(f"https://github.com/llvm/llvm-project/releases/download/llvmorg-{version}/{src_name}",
                    source_sha256 or source_digest(version, src_name))
    src = work / "src"
    src.mkdir()
    darwin = triple == DARWIN
    licenses = ("llvm", "compiler-rt") if darwin else LICENSES
    components = list(SOURCE_DIRS) if args.from_source else []
    if darwin or (profile != "base" and not args.from_source):
        components.append("compiler-rt/include/sanitizer")
    components.extend(name + "/LICENSE.TXT" for name in licenses if name not in components)
    subprocess.run(["tar", "-xf", src_tar, "-C", src, "--strip-components=1",
                    *[src_name.removesuffix(".tar.xz") + "/" + name for name in components]], check=True)

    root = work / "runtime"
    root.mkdir()
    files = runtime_files(version, triple, profile)
    if args.from_source:
        package = args.compiler_package
        compiler_version, revision = package.rsplit(".", 1)
        url = (f"https://github.com/hermeticbuild/hermetic-llvm/releases/download/llvm-{compiler_version}-{revision}/"
               f"llvm-toolchain-minimal-{compiler_version}-linux-{ARCHES[arch][1]}-musl.tar.zst")
        catalog = load_jsonc(ROOT / "toolchain/distributions/hermetic_llvm.jsonc")
        compiler = work / "compiler"
        compiler.mkdir()
        if url not in catalog:
            raise ValueError(f"no pinned hermetic-LLVM {package} package for {arch}")
        subprocess.run(["tar", "--zstd", "-xf", fetch(url, catalog[url]), "-C", compiler], check=True)
        sysroot = None
        if triple.endswith("-musl"):
            sysroot = musl_sysroot(arch, work / "sysroot", fetch)
        elif args.glibc_version:
            sysroot = glibc_sysroot(arch, args.glibc_version, work / "sysroot", fetch)
        build_source(src, compiler, work, triple, profile, args.jobs, root, files, sysroot, fat_lto=args.fat_lto)
    else:
        prefix = f"LLVM-{version}-macOS-ARM64" if darwin else f"LLVM-{version}-Linux-{ARCHES[arch][0]}"
        catalog = load_jsonc(ROOT / "toolchain/distributions/github.jsonc")
        asset = prefix + (".tar.zst" if prefix + ".tar.zst" in catalog else ".tar.xz")
        if asset not in catalog:
            raise ValueError(f"no pinned official {prefix} release" + ("" if darwin else ", try --from-source"))
        url = f"https://github.com/llvm/llvm-project/releases/download/llvmorg-{version}/{asset}"
        repack(fetch(url, catalog[asset]), prefix, root, files, include_cxx=not darwin)
    if darwin or profile != "base":
        shutil.copytree(src / "compiler-rt/include/sanitizer", root / "include/sanitizer")
    for name in files:
        if not (root / name).is_file() or not (root / name).stat().st_size:
            raise ValueError("missing runtime file " + name)
    (root / "licenses").mkdir()
    for name in licenses:
        shutil.copyfile(src / name / "LICENSE.TXT", root / "licenses" / (name + ".txt"))
    if darwin:
        return root
    for module in ("std", "std.compat"):
        if not any((root / MODULES / module).glob("*.inc")):
            raise ValueError("missing libc++ module fragments for " + module)
    defines = (root / "include" / triple / "c++/v1/__config_site").read_text().splitlines()
    if "#define _LIBCPP_ABI_VERSION 1" not in defines or "#define _LIBCPP_ABI_NAMESPACE __1" not in defines:
        raise ValueError("expected libc++ ABI version 1 with namespace __1")
    major, minor, patch = map(int, version.split("."))
    expected = f"define _LIBCPP_VERSION {major * 10000 + minor * 100 + patch}"
    if not any(line.lstrip("# ").strip() == expected for line in (root / "include/c++/v1/__config").read_text().splitlines()):
        raise ValueError("libc++ headers do not match runtime version " + version)
    return root


def produce(args, work):
    version, triple = args.version, args.triple
    arch = triple.split("-")[0]
    profile = args.profile
    target = triple
    suffix = "" if profile == "base" else "-" + profile
    if args.glibc_version:
        target = f"{arch}-linux-glibc-{args.glibc_version}"
        suffix = "-" + profile
    elif triple.endswith("-musl"):
        target = f"{arch}-linux-musl-1.2.6"
        suffix = "-" + profile
    rt = args.compiler_rt_version or version
    if rt != version:
        suffix += "-rt" + rt
    basename = f"llvm-runtime-{version}-{target}{suffix}-r{args.revision}"
    output = args.output.resolve()
    output.mkdir(exist_ok=True, parents=True)
    distdir = args.distdir or work
    distdir.mkdir(exist_ok=True, parents=True)
    inputs = {}

    def fetch(url, digest):
        path = download(url, digest, distdir)
        inputs[url] = digest
        return path

    root = stage_release(args, work / "cxx", version, args.source_sha256, fetch)
    # Clang's instrumentation format can change independently of libc++'s
    # ABI. Keep compiler-rt (including sanitizers and CRT objects) together.
    if rt != version:
        other = stage_release(args, work / "rt", rt, args.compiler_rt_source_sha256, fetch)
        components = ["lib/clang", "licenses/compiler-rt.txt"]
        if profile != "base":
            components.append("include/sanitizer")
        for path in components:
            (root / path).rename(work / Path(path).name)
            (other / path).rename(root / path)
    identity = dict(version=version, revision=args.revision, triple=triple, libcxx_abi=1, profile=profile,
                    compatible_compilers=sorted(set([rt, *args.compatible_compiler])))
    if triple == DARWIN:
        del identity["libcxx_abi"]
    if profile == "asan":
        identity["asan_ubsan"] = True
    if args.fat_lto:
        identity["fat_lto"] = True
    if args.glibc_version:
        identity["glibc_version"] = args.glibc_version
    elif triple.endswith("-musl"):
        identity["musl_version"] = "1.2.6"
    if rt != version:
        identity["compiler_rt_version"] = rt
    schema = 2 if "glibc_version" in identity or "musl_version" in identity else 1
    write_json(root / "runtime.json", dict(identity, schema_version=schema, inputs=inputs,
                                          method="source" if args.from_source else "repack"))
    filename = basename + ".tar.zst"
    # Stage on the destination filesystem and never replace a published revision.
    with tempfile.TemporaryDirectory(dir=output) as pending:
        archive = Path(pending) / filename
        pack(root, archive)
        digest = sha256(archive)
        url = args.base_url.rstrip("/") + "/" + filename if args.base_url else (output / filename).as_uri()
        entry = dict(identity, sha256=digest, url=url)
        catalog = Path(pending) / (basename + ".json")
        write_json(catalog, dict(schema_version=schema, target_runtimes={("darwin-" if triple == DARWIN else "linux-") + arch: entry}))
        for artifact in [archive, catalog]:
            final = output / artifact.name
            if not final.exists():
                os.link(artifact, final)
            elif sha256(final) != sha256(artifact):
                raise ValueError(f"refusing to replace {final}, use a new revision or output directory")
    print(digest, output / filename)
    print(output / catalog.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--version", required=True, help="LLVM runtime release, for example 23.1.8")
    parser.add_argument("--compiler-rt-version", help="Use this release of compiler-rt with the selected libc++")
    parser.add_argument("--compiler-rt-source-sha256", help="Pin the separate compiler-rt source and license input")
    parser.add_argument("--revision", type=int, default=1)
    parser.add_argument("--triple", choices=[f"{a}-unknown-linux-{abi}" for a in ARCHES for abi in ("gnu", "musl")] + [DARWIN],
                        default="x86_64-unknown-linux-gnu")
    parser.add_argument("--glibc-version", choices=["2.28", "2.36", "2.39"],
                        help="Build for a pinned GNU/Linux deployment sysroot")
    parser.add_argument("--profile", choices=list(SANITIZERS), default="base")
    parser.add_argument("--from-source", action="store_true")
    parser.add_argument("--fat-lto", action="store_true", help="Embed full LTO bitcode in native libc++ and libc++abi objects")
    parser.add_argument("--compiler-package", help="Pinned hermetic-LLVM package for source builds, e.g. 23.1.8.1")
    parser.add_argument("--compatible-compiler", action="append", default=[],
                        help="Additional exact compiler version verified with this runtime (repeatable)")
    parser.add_argument("--source-sha256", help="Pin source and license input instead of querying GitHub release metadata")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--distdir", type=Path, help="Reuse verified downloads from this directory")
    parser.add_argument("--base-url", help="Published archive directory, defaults to a local file URL")
    parser.add_argument("--jobs", type=int, default=4)
    args = parser.parse_args()
    rt = args.compiler_rt_version or args.version
    if any(not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", v) for v in [args.version, rt, *args.compatible_compiler]):
        parser.error("use exact X.Y.Z release versions")
    if any(v.split(".")[0] != rt.split(".")[0] for v in args.compatible_compiler):
        parser.error("match the compiler major with --compiler-rt-version for PGO and sanitizers")
    if args.compiler_rt_source_sha256 and rt == args.version:
        parser.error("--compiler-rt-source-sha256 requires a separate compiler-rt release")
    if args.base_url and not args.base_url.startswith(("https://", "file:///")):
        parser.error("use an HTTPS or absolute file URL")
    if args.jobs < 1 or args.revision < 1:
        parser.error("jobs and revision must be positive")
    if args.triple == DARWIN and (args.from_source or args.profile != "base" or rt != args.version):
        parser.error("Darwin repacks compiler-rt and libLTO together from one official release")
    if args.glibc_version and (not args.from_source or not args.triple.endswith("-gnu")):
        parser.error("--glibc-version requires a GNU/Linux source build")
    if args.triple.endswith("-musl") and (not args.from_source or args.profile != "base"):
        parser.error("musl requires --from-source and the base profile")
    if args.profile == "msan" and not args.from_source:
        parser.error("MSan requires --from-source to instrument libc++")
    if args.fat_lto and (not args.from_source or args.profile != "base"):
        parser.error("--fat-lto requires --from-source and the base profile")
    if args.from_source != bool(args.compiler_package) or (
        args.compiler_package and not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+", args.compiler_package)
    ):
        parser.error("supply --compiler-package X.Y.Z.R exactly when using --from-source")
    with tempfile.TemporaryDirectory() as work:
        produce(args, Path(work))


if __name__ == "__main__":
    if "BUILD_WORKSPACE_DIRECTORY" in os.environ:
        os.chdir(os.environ["BUILD_WORKSPACE_DIRECTORY"])
    main()
