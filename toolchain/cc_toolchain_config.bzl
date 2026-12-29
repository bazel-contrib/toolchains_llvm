# Copyright 2021 The Bazel Authors.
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

load("@llvm_darwin_config//:unix_cc_toolchain_config.bzl", darwin_cc_toolchain_config = "cc_toolchain_config")
load("@mboworks_bzl//bzl/paths:paths.bzl", "paths")

# buildifier: disable=bzl-visibility
load(
    "@rules_cc//cc/private/toolchain:unix_cc_toolchain_config.bzl",
    unix_cc_toolchain_config = "cc_toolchain_config",
)
load("@rules_cc//cc/toolchains:args.bzl", "cc_args")
load("@rules_cc//cc/toolchains:feature.bzl", "cc_feature")
load("@rules_cc//cc/toolchains:feature_constraint.bzl", "cc_feature_constraint")
load("@rules_cc//cc/toolchains:feature_set.bzl", "cc_feature_set")
load("@rules_cc//cc/toolchains/impl:documented_api.bzl", "cc_external_feature")
load(
    "//toolchain/internal:common.bzl",
    _archiver_path = "archiver_path",
    _check_os_arch_keys = "check_os_arch_keys",
    _os_arch_pair = "os_arch_pair",
)
load("//toolchain/internal:link_features.bzl", "link_features")
load("//toolchain/internal:target_triples.bzl", "select_target_stdlib", "target_libc_from_triple")

CPP_MODULE_ACTIONS = [
    "@rules_cc//cc/toolchains/actions:cpp20_module_compile",
    "@rules_cc//cc/toolchains/actions:cpp20_module_codegen",
    "@rules_cc//cc/toolchains/actions:cpp_module_deps_scanning",
]

# Bazel 4.* doesn't support nested starlark functions, so we cannot simplify
# _fmt_flags() by defining it as a nested function.
def _fmt_flags(flags, toolchain_path_prefix):
    return [f.format(toolchain_path_prefix = toolchain_path_prefix) for f in flags]

# Turn C++ standard library include dirs into search-path flags. A single
# -nostdinc++ disables Clang's automatic libc++ header detection so our
# explicit -cxx-isystem entries are the only ones (see the long note where
# these are emitted).
def _cxx_isystem(cpp_system_includes):
    if not cpp_system_includes:
        return []
    return ["-nostdinc++"] + [
        flag
        for include in cpp_system_includes
        for flag in ("-cxx-isystem", include)
    ]

def _idirafter(includes):
    return [
        flag
        for include in includes
        for flag in ("-idirafter", include)
    ]

# Where each sysroot layout keeps libstdc++ and the gcc runtime, as paths
# relative to the sysroot.  `{version}` is the libstdc++ version, `{multiarch}`
# the multiarch tuple (after any `multiarch` override) and `{triple}` the builtin
# one.  `gcc_crt_dirs` are also searched for crtbegin.o and friends (`-B`).
_CXX_INCLUDE_LAYOUTS = {
    "debian": {
        "libstdcxx_include_dirs": [
            "usr/include/c++/{version}",
            "usr/include/{multiarch}/c++/{version}",
            "usr/include/c++/{version}/backward",
        ],
        "gcc_crt_dirs": [],
        "gcc_lib_dirs": ["usr/lib/gcc/{multiarch}/{version}"],
    },
    "yocto": {
        "libstdcxx_include_dirs": [
            "usr/include/c++/{version}",
            "usr/include/c++/{version}/{multiarch}",
            "usr/include/c++/{version}/backward",
        ],
        "gcc_crt_dirs": ["usr/lib/{multiarch}/{version}"],
        "gcc_lib_dirs": ["usr/lib/gcc/{multiarch}/{version}"],
    },
}

def _sysroot_dirs(compiler_configuration, layout, key, sysroot_path, **substitutions):
    templates = compiler_configuration.get(key)
    if templates == None:
        templates = _CXX_INCLUDE_LAYOUTS[layout][key]
    return [paths.join(sysroot_path, t.format(**substitutions)) for t in templates]

# Macro for calling cc_toolchain_config from @bazel_tools with setting the
# right paths and flags for the tools.
def cc_toolchain_config(
        name,
        exec_arch,
        exec_os,
        target_arch,
        target_os,
        target_system_name,
        toolchain_path_prefix,
        target_toolchain_path_prefix,
        tools_path_prefix,
        wrapper_bin_prefix,
        compiler_configuration,
        cxx_builtin_include_directories,
        extra_known_features,
        extra_enabled_features,
        llvm_version,
        linker_path = "",
        linker_supports_start_end_lib = True,
        test_mold = None,
        fat_lto_mold = None,
        fat_lto_llvmgold = None):
    exec_os_arch_key = _os_arch_pair(exec_os, exec_arch)
    target_os_arch_key = _os_arch_pair(target_os, target_arch)
    _check_os_arch_keys([exec_os_arch_key, target_os_arch_key])

    # User-supplied flag templates substitute `{toolchain_path_prefix}` (and
    # friends) directly via _fmt_flags and expect a directory path ending in
    # '/'. Normalize the prefixes here so callers need not be precise. Internal
    # flags and path values use paths.join()/ensure_trailing_slash() and do not
    # depend on this.
    toolchain_path_prefix = paths.ensure_trailing_slash(toolchain_path_prefix)
    target_toolchain_path_prefix = paths.ensure_trailing_slash(target_toolchain_path_prefix)
    tools_path_prefix = paths.ensure_trailing_slash(tools_path_prefix)
    wrapper_bin_prefix = paths.ensure_trailing_slash(wrapper_bin_prefix)

    # A bunch of variables that get passed straight through to
    # `create_cc_toolchain_config_info`.
    # TODO: What do these values mean, and are they actually all correct?
    (
        toolchain_identifier,
        target_cpu,
        target_libc,
        compiler,
        abi_version,
        abi_libc_version,
        multiarch,
    ) = {
        "darwin-x86_64": (
            "clang-x86_64-darwin",
            "darwin",
            "macosx",
            "clang",
            "darwin_x86_64",
            "darwin_x86_64",
            None,
        ),
        "darwin-aarch64": (
            "clang-aarch64-darwin",
            "darwin",
            "macosx",
            "clang",
            "darwin_aarch64",
            "darwin_aarch64",
            None,
        ),
        "linux-aarch64": (
            "clang-aarch64-linux",
            "aarch64",
            "glibc",
            "clang",
            "clang",
            "glibc_unknown",
            "aarch64-linux-gnu",
        ),
        "linux-armv7": (
            "clang-armv7-linux",
            "armv7",
            "glibc",
            "clang",
            "clang",
            "glibc_unknown",
            "arm-linux-gnueabihf",
        ),
        "linux-riscv64": (
            "clang-riscv64-linux",
            "riscv64",
            "glibc",
            "clang",
            "clang",
            "glibc_unknown",
            "riscv64-linux-gnu",
        ),
        "linux-x86_64": (
            "clang-x86_64-linux",
            "k8",
            "glibc",
            "clang",
            "clang",
            "glibc_unknown",
            "x86_64-linux-gnu",
        ),
        "none-riscv32": (
            "clang-riscv32-none",
            "riscv32",
            "unknown",
            "clang",
            "unknown",
            "unknown",
            None,
        ),
        "none-riscv64": (
            "clang-riscv64-none",
            "riscv64",
            "unknown",
            "clang",
            "unknown",
            "unknown",
            None,
        ),
        "none-x86_64": (
            "clang-x86_64-none",
            "k8",
            "unknown",
            "clang",
            "unknown",
            "unknown",
            None,
        ),
        "wasm32": (
            "clang-wasm32",
            "wasm32",
            "unknown",
            "clang",
            "unknown",
            "unknown",
            None,
        ),
        "wasm64": (
            "clang-wasm64",
            "wasm64",
            "unknown",
            "clang",
            "unknown",
            "unknown",
            None,
        ),
        "wasip1-wasm32": (
            "clang-wasm32",
            "wasm32",
            "unknown",
            "clang",
            "unknown",
            "unknown",
            None,
        ),
        "wasip1-wasm64": (
            "clang-wasm64",
            "wasm64",
            "unknown",
            "clang",
            "unknown",
            "unknown",
            None,
        ),
    }[target_os_arch_key]

    if target_os == "linux" and target_libc_from_triple(target_system_name) == "musl":
        target_libc = "musl"
        abi_libc_version = "musl_unknown"

    # Unfiltered compiler flags; these are placed at the end of the command
    # line, so take precendence over any user supplied flags through --copts or
    # such.
    unfiltered_compile_flags = [
        # Do not resolve our symlinked resource prefixes to real paths.
        "-no-canonical-prefixes",
        # Reproducibility
        "-Wno-builtin-macro-redefined",
        "-D__DATE__=\"redacted\"",
        "-D__TIMESTAMP__=\"redacted\"",
        "-D__TIME__=\"redacted\"",
    ]

    major_llvm_version = int(llvm_version.split(".")[0])

    resource_dir_version = llvm_version if major_llvm_version < 16 else major_llvm_version

    runtime_version = compiler_configuration.get("compiler_rt_version", "")
    resource_root = toolchain_path_prefix if runtime_version else target_toolchain_path_prefix
    resource_dir = [
        "-resource-dir",
        paths.join(resource_root, "lib/clang", str(resource_dir_version)),
    ]
    link_resource_dir = ["-resource-dir", paths.join(target_toolchain_path_prefix, "lib/clang", runtime_version.split(".")[0])] if runtime_version else resource_dir

    # Clang's builtin headers (stddef.h, stdarg.h, intrinsics, ...). Searched
    # after the C++ standard library headers (see system_includes below).
    toolchain_builtin_include = paths.join(resource_root, "lib/clang", str(resource_dir_version), "include")

    target_flags = [
        "--target=" + target_system_name,
    ]

    # Default compiler flags:
    compile_flags = target_flags + [
        # Security
        "-U_FORTIFY_SOURCE",  # https://github.com/google/sanitizers/issues/247
        "-fstack-protector-strong",
        "-fno-omit-frame-pointer",
        # Diagnostics
        "-fcolor-diagnostics",
        "-Wall",
        "-Wthread-safety",
        "-Wself-assign",
        "-B" + paths.ensure_trailing_slash(paths.join(toolchain_path_prefix, "bin")),
    ] + resource_dir

    dbg_compile_flags = ["-g", "-fstandalone-debug"]

    fastbuild_compile_flags = []

    opt_compile_flags = [
        "-g0",
        "-O2",
        "-D_FORTIFY_SOURCE=1",
        "-DNDEBUG",
        "-ffunction-sections",
        "-fdata-sections",
    ]

    link_flags = target_flags + [
        "-no-canonical-prefixes",
        "--ld-path=" + linker_path if linker_path else "-fuse-ld=lld",
    ] + link_resource_dir

    # libc++ headers shipped with the toolchain, used when not building with
    # msan.
    #
    # These feed cpp_system_includes (emitted as -cxx-isystem) along with a
    # single -nostdinc++ at the end. -nostdinc++ disables Clang's automatic
    # detection of libc++ headers (which finds them adjacent to the clang
    # binary using an absolute path via getcwd()+argv[0]). Without this, our
    # explicit -cxx-isystem with a relative path and Clang's auto-detected
    # absolute path both point to the same directory but appear as separate
    # entries in the include search list. That breaks `#include_next` from
    # libc++ wrappers like <stdlib.h>: the "next" stdlib.h is found at the
    # duplicate path (empty due to its own header guard) instead of the C
    # library's stdlib.h, leaving types like `ldiv_t` and `size_t` undeclared.
    toolchain_cpp_system_includes = [
        paths.join(target_toolchain_path_prefix, "include", target_system_name, "c++/v1"),
        paths.join(target_toolchain_path_prefix, "include/c++/v1"),
    ]

    non_msan_link_flags = [
        "-L" + paths.join(target_toolchain_path_prefix, "lib", target_system_name),
        "-L" + paths.join(target_toolchain_path_prefix, "lib"),
    ]

    # When building with memory sanitizer, the C++ standard library must be
    # instrumented too, otherwise msan reports false positives for any data
    # flowing through it. The instrumented libc++ is supplied through the
    # `libcxx_url`/`libcxx_sha256` attributes of the LLVM distribution repo,
    # which place it under `libcxx-msan/` next to the regular toolchain. These
    # paths are only used when msan is enabled (see the msan cc_feature below).
    msan_cpp_system_includes = [
        target_toolchain_path_prefix + "libcxx-msan/include/" + target_system_name + "/c++/v1/",
        target_toolchain_path_prefix + "libcxx-msan/include/c++/v1/",
    ]

    msan_link_flags = [
        "-L{}libcxx-msan/lib/{}".format(target_toolchain_path_prefix, target_system_name),
        "-L{}libcxx-msan/lib".format(target_toolchain_path_prefix),
    ]
    if runtime_version:
        # The MSan profile already contains instrumented headers and libraries.
        msan_cpp_system_includes = toolchain_cpp_system_includes
        msan_link_flags = []

        if compiler_configuration["runtime_profile"] != "base":
            # Minimal compiler packages omit compiler-rt's sanitizer API headers.
            compile_flags.extend(["-isystem", paths.join(target_toolchain_path_prefix, "include")])
        if compiler_configuration["runtime_profile"] == "rtsan":
            # The profile requires --features=rtsan. rules_cc has no stock
            # feature that supplies the corresponding driver option.
            compile_flags.append("-fsanitize=realtime")
            link_flags.append("-fsanitize=realtime")

    # MemorySanitizer compile+link flags. Unlike asan/lsan/ubsan/tsan, msan must swap
    # the C++ standard library for an instrumented libc++. On Linux this is
    # wired through a `msan` cc_feature (see the mutually-exclusive features
    # built near the cc_toolchain_config call), so that enabling it with
    # `--features=msan` is reset in the exec configuration (via --host_features)
    # and build tools stay uninstrumented.
    #
    # asan/lsan/ubsan/tsan are provided by rules_cc's stock sanitizer cc_features
    # (defined in unix_cc_toolchain_config) and are likewise enabled via
    # `--features=asan|lsan|ubsan|tsan`, so they are not wired up here.
    msan_sanitizer_flags = [
        "-fsanitize=memory",
        "-fsanitize-memory-track-origins",
        "-fsanitize-link-c++-runtime",
    ]

    if exec_os == "darwin" and not linker_path:
        # These will get expanded by osx_cc_wrapper's `sanitize_option`
        link_flags.append("--ld-path=ld64.lld" if target_os == "darwin" else "--ld-path=ld.lld")

    stdlib = compiler_configuration["stdlib"]

    # Darwin supplies math through libSystem; avoid redundant -lm flags.
    libc_overlay = compiler_configuration.get("libc_overlay")
    if stdlib != "none" and target_os != "darwin" and not libc_overlay:
        link_flags.extend([
            "-lm",
        ])

    # Similar to link_flags, but placed later in the command line such that
    # unused symbols are not stripped.
    link_libs = []
    libunwind_link_flags = []
    compiler_rt_link_flags = []

    # Standard-library-specific linker search paths (e.g. the sysroot's
    # libstdc++/libgcc directories) and the standard library archives
    # themselves. Kept separate from the general link_flags/link_libs so they
    # can be swapped for the instrumented libc++ when msan is enabled (see the
    # msan/nomsan cc_features below).
    stdlib_link_flags = []
    stdlib_link_libs = []

    # Linker flags:
    if target_os == "darwin":
        link_flags.extend([
            "-headerpad_max_install_names",
            "-fobjc-link-runtime",
        ])

    elif target_arch not in ["wasm32", "wasm64"]:
        link_flags.extend([
            "-Wl,--build-id=md5",
            "-Wl,--hash-style=gnu",
            "-Wl,-z,relro,-z,now",
        ])

    # Pre-installed libtool on macOS has -static as default, but llvm-libtool-darwin needs it
    # explicitly. cc_common.create_link_variables does not automatically add this either if
    # output_file arg to it is None.
    archive_flags = ["-static"] if target_os == "darwin" else []

    # Flags related to C++ standard.
    # The linker has no way of knowing if there are C++ objects; so we
    # always link C++ libraries.
    cxx_standard = compiler_configuration["cxx_standard"]
    conly_flags = compiler_configuration["conly_flags"]

    # Placed first so that a `-std` in conly_flags takes precedence.
    c_standard = compiler_configuration["c_standard"]
    if c_standard:
        conly_flags = ["-std=" + c_standard] + conly_flags

    sysroot_path = compiler_configuration["sysroot_path"]

    # Follow the same convention as the `*_path_prefix` arguments: a non-empty
    # sysroot path is a directory path ending in '/' (the sysroot flag templates
    # below substitute it directly). Normalize it here so callers need not be
    # precise; leave None/empty untouched to preserve the "no sysroot" case.
    if sysroot_path:
        sysroot_path = paths.ensure_trailing_slash(sysroot_path)

    # On Darwin, -isysroot is Clang's native SDK option. Unlike --sysroot, it
    # makes the driver read SDKSettings.json, including when linking so that
    # LC_BUILD_VERSION records the SDK version rather than the deployment target.
    if target_os == "darwin" and sysroot_path:
        compile_flags.extend(["-isysroot", sysroot_path])
        link_flags.extend(["-isysroot", sysroot_path])

    # Flags related to C++ standard.
    cxx_flags = [
        "-std=" + cxx_standard,
    ]

    # System include directories accumulated per-stdlib below and turned into
    # search-path flags at the very end. C++ standard library dirs go into
    # cpp_system_includes (emitted as -cxx-isystem, plus a single -nostdinc++);
    # C/compiler system dirs go into system_includes (emitted as -idirafter so
    # they are searched after the C++ headers, which Clang requires). nostdinc
    # additionally drops Clang's default C system include paths.
    cpp_system_includes = []
    system_includes = []
    nostdinc = False

    # Allow callers to override the sysroot multiarch tuple (e.g. for
    # Yocto-style sysroots where libstdc++ headers live under
    # /usr/include/c++/<ver>/<multiarch> instead of the Debian
    # /usr/include/<multiarch>/c++/<ver> layout).
    triple = multiarch
    multiarch_override = compiler_configuration.get("multiarch", "")
    if multiarch_override:
        multiarch = multiarch_override
    cxx_include_layout = compiler_configuration.get("cxx_include_layout", "") or "debian"
    if cxx_include_layout not in _CXX_INCLUDE_LAYOUTS:
        fail("Invalid cxx_include_layout: " + cxx_include_layout)

    is_xcompile = not (exec_os == target_os and exec_arch == target_arch)

    if not stdlib and is_xcompile:
        # buildifier: disable=print
        print("WARNING: Using libc++ for host architecture while cross compiling, this is " +
              "probably not what you want. Explicitly set standard_libraries to libc++ to silence.")

    # The exec archive normally has only its own architecture's runtimes. A
    # separate target root instead supplies the matching target libc++, even
    # for cross-compilation. Naming the exec root again does not provide target
    # runtimes; retain the existing GNU fallback for that case too.
    stdlib = select_target_stdlib(
        stdlib,
        exec_os,
        exec_arch,
        target_os,
        target_arch,
        toolchain_path_prefix,
        target_toolchain_path_prefix,
    )

    # "dynamic-stdc++"[-<ver>] is libstdc++ linked dynamically rather than
    # statically. Normalize it back to the equivalent "stdc++" stdlib and
    # remember the choice so the linker picks libstdc++.so over libstdc++.a.
    dynamic_stdcxx = False
    if stdlib == "dynamic-stdc++":
        dynamic_stdcxx = True
        stdlib = "stdc++"
    elif stdlib.startswith("dynamic-stdc++-"):
        dynamic_stdcxx = True
        stdlib = "stdc++-" + stdlib[len("dynamic-stdc++-"):]

    if stdlib == "builtin-libc++":
        # NB: -stdlib=libc++ is intentionally NOT passed. It is only a
        # compile-time header-selection flag (cxx_flags never reach the link
        # action; libc++ is linked explicitly below), and the libc++ headers are
        # already located explicitly via -nostdinc++ + -cxx-isystem (see
        # cpp_system_includes / _cxx_isystem). Passing it therefore has no effect
        # and triggers -Wunused-command-line-argument on every object file.
        system_includes.append(toolchain_builtin_include)
        if target_os == "darwin":
            # On macOS, use the SDK's libc++ entirely (headers + linking).
            # Clang's driver would otherwise auto-include the toolchain's
            # bundled libc++ headers (the LLVM version we built), creating an
            # ABI mismatch with the SDK's libc++.tbd that gets picked up via
            # the sysroot. The -nostdinc++ emitted with cpp_system_includes
            # disables Clang's default libc++ header search; here we point at
            # the SDK's headers instead of the toolchain's.
            cpp_system_includes = [
                paths.join(sysroot_path, "usr/include/c++/v1"),
            ]

            # Several system libraries on macOS dynamically link libc++ and
            # libc++abi, so static linking them becomes a problem. We need to
            # ensure that they are dynamic linked from the system sysroot and
            # not static linked from the toolchain, so explicitly have the
            # sysroot directory on the search path.
            #
            # The toolchain lib directory is intentionally NOT added to the
            # search path here. In sandboxed execution, the toolchain's lib/
            # directory is empty (only declared outputs are present), so the
            # previous -L flag was a harmless no-op. However, with
            # --spawn_strategy=local, the full toolchain lib/ directory is
            # visible to the linker, and ld64 discovers dylibs like
            # libunwind.1.dylib via the -L search path. These get baked into
            # the binary as LC_LOAD_DYLIB entries with @rpath install names
            # that fail at runtime because the toolchain directory is not in
            # the binary's @rpath search path.
            #
            # libunwind_link_flags is left empty on macOS because libunwind
            # is unconditionally provided by libSystem.B.dylib (clang always
            # passes -lSystem via Darwin.cpp). The toolchain's libunwind is
            # redundant and its dylib causes the runtime failure described
            # above, so the libunwind config flag has no effect on macOS.
            link_flags.extend([
                "-L" + paths.join(sysroot_path, "usr/lib"),
                "-lc++",
                "-lc++abi",
                "-Bdynamic",
            ])
        else:
            # For single-platform builds, we can statically link the bundled
            # libraries.
            stdlib_link_libs.extend([
                "-l:libc++.a",
                "-l:libc++abi.a",
            ])
            compiler_rt_link_flags = ["-rtlib=compiler-rt"]
            libunwind_link_flags = [
                "-l:libunwind.a",
                # To support libunwind.
                "-lpthread",
                "-ldl",
            ]

    elif stdlib == "libc++":
        # As in the builtin-libc++ branch, -stdlib=libc++ is redundant: libc++ is
        # located via -nostdinc++/-cxx-isystem and linked explicitly below, and
        # on darwin (where -nostdinc++ is not emitted) clang already defaults to
        # libc++. Passing it only produces -Wunused-command-line-argument.
        stdlib_link_libs.extend([
            "-l:libc++.a",
            "-l:libc++abi.a",
        ])
    elif stdlib.startswith("stdc++"):
        # We use libgcc when using libstdc++ from a sysroot. Most libstdc++
        # builds link to libgcc, which means we need to use libgcc's exception
        # handling implementation, not the separate one in compiler-rt.
        # Unfortunately, clang sometimes emits code incompatible with libgcc,
        # see <https://bugs.llvm.org/show_bug.cgi?id=27455> and
        # <https://lists.llvm.org/pipermail/cfe-dev/2016-April/048466.html> for
        # example. This seems to be a commonly-used configuration with clang
        # though, so it's probably good enough for most people.
        stdlib_link_flags.extend([
            "-L" + paths.join(target_toolchain_path_prefix, "lib", target_system_name),
            "-L" + paths.join(target_toolchain_path_prefix, "lib"),
        ])

        # Place the libstdc++ link in `link_libs` (after the object files) so
        # `--gc-sections` does not strip otherwise-unreferenced symbols (see
        # upstream #625). `dynamic_stdcxx` selects the shared variant.
        if dynamic_stdcxx:
            stdlib_link_libs.extend([
                "-l:libstdc++.so",
            ])
        else:
            stdlib_link_libs.extend([
                "-l:libstdc++.a",
            ])
        if stdlib == "stdc++":
            cxx_flags.extend([
                "-stdlib=libstdc++",
            ])
        elif stdlib.startswith("stdc++-"):
            if sysroot_path == None:
                fail("Need a sysroot to link against stdc++")

            # -stdlib does nothing when using -nostdinc besides produce a warning
            # that it's unused, so don't use it here.
            libstdcxx_version = stdlib[len("stdc++-"):]

            # Where libstdc++'s headers and the gcc runtime live in the sysroot:
            # the layout's templates, unless overridden per target.
            layout_vars = dict(version = libstdcxx_version, multiarch = multiarch, triple = triple)
            cpp_system_includes = _sysroot_dirs(compiler_configuration, cxx_include_layout, "libstdcxx_include_dirs", sysroot_path, **layout_vars)

            # Clang really wants C system header includes after C++ ones, so
            # drop the default C system paths and add the toolchain's builtin
            # headers via system_includes (-idirafter).
            nostdinc = True
            system_includes.append(toolchain_builtin_include)

            for dir in _sysroot_dirs(compiler_configuration, cxx_include_layout, "gcc_crt_dirs", sysroot_path, **layout_vars):
                stdlib_link_flags.extend([
                    "-B" + paths.ensure_trailing_slash(dir),
                    "-Wl,-L" + paths.ensure_trailing_slash(dir),
                ])
            stdlib_link_flags.extend(["-L" + dir for dir in _sysroot_dirs(compiler_configuration, cxx_include_layout, "gcc_lib_dirs", sysroot_path, **layout_vars)])
        else:
            fail("Invalid stdlib: " + stdlib)
    elif stdlib == "libc":
        pass
    elif stdlib == "none":
        cxx_flags = [
            "-nostdlib",
        ]
        link_flags.extend([
            "-nostdlib",
        ])
    else:
        fail("Unknown value passed for stdlib: {stdlib}".format(stdlib = stdlib))

    # On macOS the libc++ headers come from the SDK (see above), not the
    # toolchain, so do not add the toolchain's libc++ include paths.
    use_toolchain_libcxx_paths = stdlib in ["builtin-libc++", "libc++"] and target_os != "darwin"
    if use_toolchain_libcxx_paths:
        cpp_system_includes = toolchain_cpp_system_includes

    cpp_modules_enabled_features = []
    if major_llvm_version >= 14:
        # With C++20, Clang defaults to using C++ rather than Clang modules,
        # which breaks Bazel's `use_module_maps` feature, which is used by
        # `layering_check`. Disable C++ modules by default, but not when the
        # caller explicitly enables Bazel's `cpp_modules` feature.
        # https://github.com/llvm/llvm-project/commit/0556138624edf48621dd49a463dbe12e7101f17d
        cc_external_feature(
            name = name + "_cpp_modules",
            feature_name = "cpp_modules",
            overridable = False,
        )
        cc_feature_constraint(
            name = name + "_not_cpp_modules",
            none_of = [":" + name + "_cpp_modules"],
        )
        cc_args(
            name = name + "_disable_cpp_modules_args",
            actions = ["@rules_cc//cc/toolchains/actions:cpp_compile_actions"],
            args = [
                "-Xclang",
                "-fno-cxx-modules",
                "-Wno-module-import-in-extern-c",
            ],
            requires_any_of = [":" + name + "_not_cpp_modules"],
        )
        cc_feature(
            name = name + "_disable_cpp_modules",
            feature_name = name + "_disable_cpp_modules",
            args = [":" + name + "_disable_cpp_modules_args"],
        )
        cc_args(
            name = name + "_relocatable_cpp_modules_args",
            actions = [
                "@rules_cc//cc/toolchains/actions:cpp_compile_actions",
            ] + CPP_MODULE_ACTIONS,
            args = [
                "-Xclang",
                "-fmodule-file-home-is-cwd",
                "-Xclang",
                "-fbuiltin-headers-in-system-modules",
                "-Xclang",
                "-fmodules-embed-all-files",
            ],
            requires_any_of = [":" + name + "_cpp_modules"],
        )
        cc_feature(
            name = name + "_relocatable_cpp_modules",
            feature_name = name + "_relocatable_cpp_modules",
            args = [":" + name + "_relocatable_cpp_modules_args"],
        )
        cpp_modules_enabled_features = [
            ":" + name + "_disable_cpp_modules",
            ":" + name + "_relocatable_cpp_modules",
        ]

    # Write module map paths relative to the execroot.  Relative to each
    # map, they grow with every `extern module` hop until they pass PATH_MAX
    # and Clang silently drops headers, breaking layering_check.
    cc_args(
        name = name + "_module_map_home_cwd_args",
        actions = [
            "@rules_cc//cc/toolchains/actions:c_compile_actions",
            "@rules_cc//cc/toolchains/actions:cpp_compile_actions",
        ] + CPP_MODULE_ACTIONS,
        args = [
            "-Xclang",
            "-fmodule-map-file-home-is-cwd",
        ],
    )
    cc_feature(
        name = name + "_module_map_home_cwd",
        feature_name = "module_map_home_cwd",
        args = [":" + name + "_module_map_home_cwd_args"],
    )

    opt_link_flags = ["-Wl,--gc-sections"] if target_os == "linux" else []

    # Coverage flags:
    coverage_compile_flags = ["-fprofile-instr-generate", "-fcoverage-mapping"]
    coverage_link_flags = ["-fprofile-instr-generate"]

    ## NOTE: framework paths is missing here; unix_cc_toolchain_config
    ## doesn't seem to have a feature for this.

    ## NOTE: make variables are missing here; unix_cc_toolchain_config doesn't
    ## pass these to `create_cc_toolchain_config_info`.

    # The requirements here come from
    # https://cs.opensource.google/bazel/bazel/+/master:src/main/starlark/builtins_bzl/common/cc/cc_toolchain_provider_helper.bzl;l=75;drc=f0150efd1cca473640269caaf92b5a23c288089d
    # https://cs.opensource.google/bazel/bazel/+/master:src/main/java/com/google/devtools/build/lib/rules/cpp/CcModule.java;l=1257;drc=6743d76f9ecde726d592e88d8914b9db007b1c43
    # https://cs.opensource.google/bazel/bazel/+/refs/tags/7.0.0:tools/cpp/unix_cc_toolchain_config.bzl;l=192,201;drc=044a14cca2747aeff258fc71eaeb153c08cb34d5
    # https://github.com/bazelbuild/rules_cc/blob/fe41fc4ea219c9d3680ee536bba6681f3baf838e/cc/private/toolchain/unix_cc_toolchain_config.bzl#L1887
    # NOTE: Ensure these are listed in toolchain_tools in toolchain/internal/common.bzl.
    tool_paths = {
        "ar": _archiver_path(target_os, tools_path_prefix),
        "cpp": paths.join(tools_path_prefix, "clang-cpp"),
        "cpp-module-deps-scanner": paths.join(wrapper_bin_prefix, "cpp_module_deps_scanner.sh"),
        "dwp": paths.join(tools_path_prefix, "llvm-dwp"),
        "gcc": paths.join(wrapper_bin_prefix, "cc_wrapper.sh"),
        "gcov": paths.join(tools_path_prefix, "llvm-profdata"),
        "ld": linker_path if linker_path else paths.join(tools_path_prefix, "ld.lld"),
        "llvm-cov": paths.join(tools_path_prefix, "llvm-cov"),
        "llvm-profdata": paths.join(tools_path_prefix, "llvm-profdata"),
        "nm": paths.join(tools_path_prefix, "llvm-nm"),
        "objcopy": paths.join(tools_path_prefix, "llvm-objcopy"),
        "objdump": paths.join(tools_path_prefix, "llvm-objdump"),
        "strip": paths.join(tools_path_prefix, "llvm-strip"),
        "parse_headers": paths.join(wrapper_bin_prefix, "cc_wrapper.sh"),
    }

    # Start/end library support is a property of the selected linker, not of
    # clang. Bundled LLD supports it; arbitrary local linkers are conservative.
    supports_start_end_lib = linker_supports_start_end_lib

    # Replace flags with any user-provided overrides. compile_flags, cxx_flags
    # and link_flags cannot: their defaults include computed values.
    if compiler_configuration["compile_flags"] != None:
        compile_flags.extend(_fmt_flags(compiler_configuration["compile_flags"], toolchain_path_prefix))
    if compiler_configuration["cxx_flags"] != None:
        cxx_flags.extend(_fmt_flags(compiler_configuration["cxx_flags"], toolchain_path_prefix))
    if compiler_configuration["link_flags"] != None:
        link_flags.extend(_fmt_flags(compiler_configuration["link_flags"], toolchain_path_prefix))
    if compiler_configuration["archive_flags"] != None:
        archive_flags = _fmt_flags(compiler_configuration["archive_flags"], toolchain_path_prefix)
    if compiler_configuration["link_libs"] != None:
        link_libs = _fmt_flags(compiler_configuration["link_libs"], toolchain_path_prefix)
    if compiler_configuration["opt_compile_flags"] != None:
        opt_compile_flags = _fmt_flags(compiler_configuration["opt_compile_flags"], toolchain_path_prefix)
    if compiler_configuration["opt_link_flags"] != None:
        opt_link_flags = _fmt_flags(compiler_configuration["opt_link_flags"], toolchain_path_prefix)
    if compiler_configuration["dbg_compile_flags"] != None:
        dbg_compile_flags = _fmt_flags(compiler_configuration["dbg_compile_flags"], toolchain_path_prefix)
    if compiler_configuration["fastbuild_compile_flags"] != None:
        fastbuild_compile_flags = _fmt_flags(compiler_configuration["fastbuild_compile_flags"], toolchain_path_prefix)
    if compiler_configuration["coverage_compile_flags"] != None:
        coverage_compile_flags = _fmt_flags(compiler_configuration["coverage_compile_flags"], toolchain_path_prefix)
    if compiler_configuration["coverage_link_flags"] != None:
        coverage_link_flags = _fmt_flags(compiler_configuration["coverage_link_flags"], toolchain_path_prefix)
    if compiler_configuration["unfiltered_compile_flags"] != None:
        unfiltered_compile_flags = _fmt_flags(compiler_configuration["unfiltered_compile_flags"], toolchain_path_prefix)

    # Turn the accumulated include directories into search-path flags. The C++
    # standard library dirs are searched first (-cxx-isystem) and the C/system
    # dirs after them (-idirafter), which is what Clang expects.
    #
    # Two include-path variants are computed: the configured stdlib's headers
    # and the instrumented libc++ that msan requires. msan always uses the
    # instrumented libc++ (an instrumented runtime requires an instrumented
    # standard library), so even when the configured stdlib is libstdc++ the
    # msan variant switches to the libc++ headers and drops -nostdinc (Clang
    # then derives the sysroot's C system includes from --sysroot, exactly as a
    # normal libc++ build does). On Linux the two variants are carried by the
    # msan/nomsan cc_features; on other platforms the configured-stdlib variant
    # is folded into compile_flags/cxx_flags at the cc_toolchain_config call.
    external_include_paths = []
    if sysroot_path != None:
        external_include_paths = [
            paths.join(sysroot_path, "usr/local/include"),
        ]
        if multiarch != None:
            external_include_paths.extend([
                paths.join(sysroot_path, "usr", multiarch, "include"),
                paths.join(sysroot_path, "usr/include", multiarch),
            ])
        external_include_paths.extend([
            paths.join(sysroot_path, "usr/include"),
            paths.join(sysroot_path, "include"),
        ])

    # Configured-stdlib include flags. With -nostdinc (libstdc++) Clang no
    # longer derives the sysroot's C system include paths from --sysroot, so
    # add them explicitly as -idirafter; they are searched after the compiler
    # builtin headers (system_includes) and the C++ standard library headers
    # (cpp_system_includes, via -cxx-isystem). Clang orders the -cxx-isystem
    # (CXXSystem) group after the -isystem (System) group, so the C library
    # headers must land in the later -idirafter (After) group for #include_next
    # from libstdc++ wrappers like <cstdlib> to resolve to them.
    normal_compile_include_flags = (["-nostdinc"] if nostdinc else []) + _idirafter(system_includes)
    if sysroot_path != None and nostdinc:
        normal_compile_include_flags = normal_compile_include_flags + _idirafter(external_include_paths)

    # Instrumented-libc++ include flags (msan). Uses the toolchain's builtin
    # headers via -idirafter with -nostdinc left off so the sysroot's C system
    # headers are auto-derived from --sysroot.
    msan_compile_include_flags = _idirafter([toolchain_builtin_include])

    # Two C++-standard-library variants: the configured stdlib (the "default"
    # branch below) and the instrumented libc++ that msan requires. On Linux
    # these are wired into mutually-exclusive cc_features so msan can be toggled
    # with `--features=msan` (which Bazel resets to `--host_features` in the
    # exec configuration, keeping build tools uninstrumented). MSan is only
    # supported on Linux, so elsewhere only the configured stdlib is used.
    default_cxx_isystem_flags = _cxx_isystem(cpp_system_includes)
    msan_cxx_isystem_flags = _cxx_isystem(msan_cpp_system_includes)
    default_link_search_flags = non_msan_link_flags if use_toolchain_libcxx_paths else stdlib_link_flags

    # msan forces libc++ (-stdlib=libc++) and links the instrumented libc++
    # instead of libstdc++/libgcc, so it additionally needs compiler-rt and
    # libunwind.
    msan_extra_link_flags = msan_link_flags + ["-stdlib=libc++", "-rtlib=compiler-rt", "-l:libunwind.a", "-lpthread", "-ldl"]
    msan_link_libs = ["-l:libc++.a", "-l:libc++abi.a"]
    if runtime_version:
        # Path inputs prevent a missing library from resolving to a host copy.
        runtime_lib = paths.join(target_toolchain_path_prefix, "lib", target_system_name)
        stdlib_link_libs = [paths.join(runtime_lib, name_) for name_ in ["libc++.a", "libc++abi.a"]]
        libunwind_link_flags = [paths.join(runtime_lib, "libunwind.a"), "-lpthread", "-ldl"]
        msan_link_libs = stdlib_link_libs
        msan_extra_link_flags = ["-rtlib=compiler-rt"] + libunwind_link_flags

    is_linux = target_os == "linux"

    msan_feature_labels = []
    nomsan_feature_labels = []
    if is_linux:
        # msan is enabled via `--features=msan`. The `msan` cc_feature carries
        # the instrumented-libc++ and sanitizer flags; the default-stdlib flags
        # live in an always-on `<name>_nomsan_stdlib` feature whose args are
        # gated `none_of = [msan]`, so enabling msan swaps the configured C++
        # standard library for the instrumented libc++. Build tools run in the
        # exec config, where --features is reset to --host_features, so they
        # keep the default (uninstrumented) stdlib and stay uninstrumented.
        cc_args(
            name = name + "_msan_compile_args",
            actions = [
                "@rules_cc//cc/toolchains/actions:c_compile",
                "@rules_cc//cc/toolchains/actions:cpp_compile_actions",
            ] + CPP_MODULE_ACTIONS,
            args = msan_compile_include_flags + msan_sanitizer_flags,
        )
        cc_args(
            name = name + "_msan_cxx_args",
            actions = [
                "@rules_cc//cc/toolchains/actions:cpp_compile_actions",
            ] + CPP_MODULE_ACTIONS,
            args = msan_cxx_isystem_flags,
        )
        cc_args(
            name = name + "_msan_link_args",
            actions = ["@rules_cc//cc/toolchains/actions:link_actions"],
            args = msan_extra_link_flags + msan_link_libs + msan_sanitizer_flags,
        )
        cc_feature(
            name = name + "_msan",
            feature_name = "msan",
            args = [
                ":" + name + "_msan_compile_args",
                ":" + name + "_msan_cxx_args",
                ":" + name + "_msan_link_args",
            ],
        )
        msan_feature_labels = [":" + name + "_msan"]

        # Constraint satisfied only when the msan feature is NOT enabled. The
        # default-stdlib args below require it, so they are dropped under msan.
        cc_feature_set(
            name = name + "_msan_set",
            all_of = [":" + name + "_msan"],
        )
        cc_feature_constraint(
            name = name + "_not_msan",
            none_of = [":" + name + "_msan_set"],
        )

        nomsan_args = []
        if normal_compile_include_flags:
            cc_args(
                name = name + "_nomsan_compile_args",
                actions = [
                    "@rules_cc//cc/toolchains/actions:cpp_compile_actions",
                ] + CPP_MODULE_ACTIONS,
                args = normal_compile_include_flags,
                requires_any_of = [":" + name + "_not_msan"],
            )
            nomsan_args.append(":" + name + "_nomsan_compile_args")
        if default_cxx_isystem_flags:
            cc_args(
                name = name + "_nomsan_cxx_args",
                actions = [
                    "@rules_cc//cc/toolchains/actions:cpp_compile_actions",
                ] + CPP_MODULE_ACTIONS,
                args = default_cxx_isystem_flags,
                requires_any_of = [":" + name + "_not_msan"],
            )
            nomsan_args.append(":" + name + "_nomsan_cxx_args")
        nomsan_link_flags = default_link_search_flags + stdlib_link_libs
        if nomsan_link_flags:
            cc_args(
                name = name + "_nomsan_link_args",
                actions = ["@rules_cc//cc/toolchains/actions:link_actions"],
                args = nomsan_link_flags,
                requires_any_of = [":" + name + "_not_msan"],
            )
            nomsan_args.append(":" + name + "_nomsan_link_args")

        # Enabled by default via extra_enabled_features below (the cc_feature
        # rule always declares features disabled; the enabled state is set when
        # the toolchain wires it through extra_enabled_features).
        cc_feature(
            name = name + "_nomsan_stdlib",
            feature_name = name + "_nomsan_stdlib",
            args = nomsan_args,
        )
        nomsan_feature_labels = [":" + name + "_nomsan_stdlib"]

        # The stdlib include/link flags live in the msan/nomsan cc_features
        # above, so keep them out of the always-on baked flag lists.
        baked_compile_include_flags = []
        baked_cxx_isystem_flags = []
        baked_link_stdlib_flags = []
        baked_link_libs_stdlib = []
    else:
        # Bazel silently ignores a requested feature that the selected
        # cc_toolchain does not declare. Declare msan on unsupported targets
        # and pass a private marker that the compiler wrapper turns into a
        # prominent fatal error, rather than allowing an uninstrumented build.
        cc_args(
            name = name + "_unsupported_msan_args",
            actions = [
                "@rules_cc//cc/toolchains/actions:c_compile",
                "@rules_cc//cc/toolchains/actions:cpp_compile_actions",
                "@rules_cc//cc/toolchains/actions:link_actions",
            ] + CPP_MODULE_ACTIONS,
            args = ["--toolchains_llvm-unsupported-msan={}".format(target_os.upper())],
        )
        cc_feature(
            name = name + "_unsupported_msan",
            feature_name = "msan",
            args = [":" + name + "_unsupported_msan_args"],
        )
        msan_feature_labels = [":" + name + "_unsupported_msan"]

        # Non-Linux toolchains always use the configured standard library and
        # never the instrumented libc++.
        baked_compile_include_flags = normal_compile_include_flags
        baked_cxx_isystem_flags = default_cxx_isystem_flags
        baked_link_stdlib_flags = default_link_search_flags
        baked_link_libs_stdlib = stdlib_link_libs

    # asan/lsan/ubsan/tsan are rules_cc's stock sanitizer cc_features, enabled via
    # `--features=asan|lsan|ubsan|tsan`. They link via a plain `-fsanitize=...`, which
    # does not pull Clang's C++ sanitizer runtime, so C++ programs fail to link
    # (e.g. ubsan's vptr handlers, __ubsan_*_type_cache). Augment each stock
    # feature with `-fsanitize-link-c++-runtime`; ubsan additionally gets
    # `-fsanitize=bounds` and `-fsanitize=nullability` (checks not in the default
    # `undefined` group).
    #
    # The augmentation flags are selected on config_settings that match
    # `--features=...` (see //toolchain/config). Keying on `--features` (rather
    # than a //toolchain/config flag) means the augmentation is reset to
    # `--host_features` in the exec configuration, so build tools stay
    # uninstrumented -- matching how the stock features themselves behave.
    #
    # Sanitizers combine (`--features=asan --features=ubsan` is a supported
    # build), and the use_* settings all match at once when they do. A single
    # select() keyed on several of them is then an ambiguous match and Bazel
    # fails analysis, so the flags are assembled from selects that each key on
    # exactly one condition: what asan/lsan/ubsan/tsan share keys on
    # use_common_sanitizer, what only ubsan needs keys on use_ubsan. msan is
    # not involved -- it is carried by the msan/nomsan cc_features below, not by
    # a select(); see //toolchain/config.
    sanitizer_compile_flags = select({
        str(Label("@toolchains_llvm//toolchain/config:use_ubsan")): [
            "-fsanitize=bounds",
            "-fsanitize=nullability",
        ],
        "//conditions:default": [],
    })
    sanitizer_link_flags = select({
        str(Label("@toolchains_llvm//toolchain/config:use_common_sanitizer")): [
            "-fsanitize-link-c++-runtime",
        ],
        "//conditions:default": [],
    }) + select({
        str(Label("@toolchains_llvm//toolchain/config:use_ubsan")): [
            "-fsanitize=bounds",
            "-fsanitize=nullability",
        ],
        "//conditions:default": [],
    })

    # On macOS the sanitizer runtimes are dynamic-only: Clang links sanitized
    # binaries against `@rpath/libclang_rt.<san>_osx_dynamic.dylib`, which must
    # be locatable when the binary runs from its runfiles (e.g. `bazel test`).
    # The darwin cc_toolchain exposes the matching runtime dylib through
    # `dynamic_runtime_lib` (see the BUILD template in internal/configure.bzl),
    # but Bazel only consults that attribute when the `static_link_cpp_runtimes`
    # feature is enabled. The stock feature is defined (disabled) inside
    # unix_cc_toolchain_config and cannot be enabled there directly, so enable
    # it transitively: a tiny always-empty feature that `implies` it, wired into
    # `extra_enabled_features` only when a sanitizer feature is on (the same
    # `--features`-matching config_settings as the flag augmentation above, so
    # exec-configuration builds stay unaffected).
    sanitizer_runtime_features = []
    darwin_legacy_features = []
    if target_os == "darwin":
        # Bazel 7/8 synthesize a Linux static_libgcc feature if it is absent.
        # Declare it explicitly without flags: sanitizer runtime runfiles need
        # static_link_cpp_runtimes, but Darwin cannot accept -static-libgcc.
        cc_feature(
            name = name + "_darwin_static_libgcc",
            feature_name = "static_libgcc",
        )
        darwin_legacy_features = [":" + name + "_darwin_static_libgcc"]
        cc_feature(
            name = name + "_sanitizer_runtime_runfiles",
            feature_name = name + "_sanitizer_runtime_runfiles",
            implies = ["@rules_cc//cc/toolchains/features:static_link_cpp_runtimes"],
        )
        runfiles_feature_label = ":" + name + "_sanitizer_runtime_runfiles"
        sanitizer_runtime_features = select({
            str(Label("@toolchains_llvm//toolchain/config:use_common_sanitizer")): [runfiles_feature_label],
            "//conditions:default": [],
        })

    darwin_thin_lto_features = []
    if target_os == "darwin":
        # rules_cc only declares thin_lto for ELF targets. Declaring that
        # exact C++ feature here would activate Bazel's distributed LTO path,
        # which requires --start-lib and ELF indexing options Apple ld lacks.
        # Instead translate the build/host feature request into linker-managed
        # ThinLTO, equivalent to passing -flto=thin at compile and link time.
        # This deliberately does not interpret rule-local feature attributes.
        cc_args(
            name = name + "_darwin_thin_lto_args",
            actions = [
                "@rules_cc//cc/toolchains/actions:c_compile",
                "@rules_cc//cc/toolchains/actions:cpp_compile",
                "@rules_cc//cc/toolchains/actions:cpp_module_compile",
                "@rules_cc//cc/toolchains/actions:cpp_module_codegen",
                "@rules_cc//cc/toolchains/actions:cpp20_module_compile",
                "@rules_cc//cc/toolchains/actions:cpp20_module_codegen",
                "@rules_cc//cc/toolchains/actions:objc_compile",
                "@rules_cc//cc/toolchains/actions:objcpp_compile",
                "@rules_cc//cc/toolchains/actions:link_actions",
            ],
            args = ["-flto=thin"],
        )
        cc_feature(
            name = name + "_darwin_thin_lto",
            feature_name = name + "_darwin_thin_lto",
            args = [":" + name + "_darwin_thin_lto_args"],
        )
        darwin_thin_lto_features = select({
            str(Label("@toolchains_llvm//toolchain/config:use_thin_lto")): [":" + name + "_darwin_thin_lto"],
            "//conditions:default": [],
        })

    if compiler_configuration["extra_compile_flags"] != None:
        compile_flags.extend(_fmt_flags(compiler_configuration["extra_compile_flags"], toolchain_path_prefix))
    if compiler_configuration["extra_cxx_flags"] != None:
        cxx_flags.extend(_fmt_flags(compiler_configuration["extra_cxx_flags"], toolchain_path_prefix))
    if compiler_configuration["extra_link_flags"] != None:
        link_flags.extend(_fmt_flags(compiler_configuration["extra_link_flags"], toolchain_path_prefix))
    if compiler_configuration["extra_archive_flags"] != None:
        archive_flags.extend(_fmt_flags(compiler_configuration["extra_archive_flags"], toolchain_path_prefix))
    if compiler_configuration["extra_link_libs"] != None:
        link_libs.extend(_fmt_flags(compiler_configuration["extra_link_libs"], toolchain_path_prefix))
    if compiler_configuration["extra_opt_compile_flags"] != None:
        opt_compile_flags.extend(_fmt_flags(compiler_configuration["extra_opt_compile_flags"], toolchain_path_prefix))
    if compiler_configuration["extra_opt_link_flags"] != None:
        opt_link_flags.extend(_fmt_flags(compiler_configuration["extra_opt_link_flags"], toolchain_path_prefix))
    if compiler_configuration["extra_dbg_compile_flags"] != None:
        dbg_compile_flags.extend(_fmt_flags(compiler_configuration["extra_dbg_compile_flags"], toolchain_path_prefix))
    if compiler_configuration["extra_coverage_compile_flags"] != None:
        coverage_compile_flags.extend(_fmt_flags(compiler_configuration["extra_coverage_compile_flags"], toolchain_path_prefix))
    if compiler_configuration["extra_coverage_link_flags"] != None:
        coverage_link_flags.extend(_fmt_flags(compiler_configuration["extra_coverage_link_flags"], toolchain_path_prefix))
    if compiler_configuration["extra_unfiltered_compile_flags"] != None:
        unfiltered_compile_flags.extend(_fmt_flags(compiler_configuration["extra_unfiltered_compile_flags"], toolchain_path_prefix))

    # Archive extraction depends on unresolved symbols. Keep the overlay
    # after objects and C++ libraries, before libm and the driver's implicit
    # libc. Resolve the label through rules_cc, including for external repos.
    if libc_overlay:
        # The format attribute accepts single-file targets, not source labels.
        native.filegroup(
            name = name + "_libc_overlay_archive",
            srcs = [libc_overlay],
        )
        cc_args(
            name = name + "_libc_overlay_args",
            actions = ["@rules_cc//cc/toolchains/actions:link_actions"],
            args = ["{archive}", "-lm"],
            format = {"archive": ":" + name + "_libc_overlay_archive"},
        )
        cc_feature(
            name = name + "_libc_overlay",
            feature_name = name + "_libc_overlay",
            args = [":" + name + "_libc_overlay_args"],
        )
        extra_enabled_features = extra_enabled_features + [":" + name + "_libc_overlay"]

    if target_os == "linux":
        extra_known_features = extra_known_features + link_features(
            name,
            default_lld = not linker_path,
            test_mold = test_mold,
            release_mold = fat_lto_mold,
            llvmgold = fat_lto_llvmgold,
            lld = paths.join(toolchain_path_prefix, "bin/ld.lld"),
            llvm_major = major_llvm_version,
        )
        if supports_start_end_lib:
            supports_start_end_lib = select({
                ":" + name + "_supports_start_end_lib": True,
                "//conditions:default": False,
            })
    else:
        native.filegroup(name = name + "_optional_linker_files", srcs = [])

    # rules_cc >= 0.2.30's Unix helper has only ELF/Linux defaults. Preserve
    # Darwin's archive flags, dylib names/install names, rpaths and sanitizer
    # behavior independently, while still using the selected LLVM binaries.
    config_rule = darwin_cc_toolchain_config if target_os == "darwin" else unix_cc_toolchain_config
    config_rule(
        name = name,
        cpu = target_cpu,
        compiler = compiler,
        toolchain_identifier = toolchain_identifier,
        host_system_name = exec_arch,
        target_system_name = target_system_name,
        target_libc = target_libc,
        abi_version = abi_version,
        abi_libc_version = abi_libc_version,
        cxx_builtin_include_directories = cxx_builtin_include_directories,
        tool_paths = tool_paths,
        compile_flags = compile_flags + baked_compile_include_flags + sanitizer_compile_flags,
        fastbuild_compile_flags = fastbuild_compile_flags,
        dbg_compile_flags = dbg_compile_flags,
        opt_compile_flags = opt_compile_flags,
        conly_flags = conly_flags,
        cxx_flags = baked_cxx_isystem_flags + cxx_flags,
        link_flags = link_flags + select({str(Label("@toolchains_llvm//toolchain/config:use_compiler_rt")): compiler_rt_link_flags, "//conditions:default": []}) +
                     # Standard library search paths and msan's libc++ forcing
                     # flags. On Linux these live in the msan/nomsan cc_features
                     # (baked_link_stdlib_flags is empty); elsewhere only the
                     # configured stdlib's search paths are used.
                     baked_link_stdlib_flags +
                     # asan/ubsan/tsan C++ runtime linking and ubsan's extra
                     # checks, selected on the matching --features (see above).
                     sanitizer_link_flags,
        archive_flags = archive_flags,
        # Standard library archives. On Linux these live in the cc_features
        # (baked_link_libs_stdlib is empty); elsewhere the configured stdlib's
        # archives.
        # Keep libunwind after libc++/libc++abi. Traditional linkers process
        # static archives from left to right and do not revisit an earlier
        # libunwind archive when libc++abi later introduces _Unwind_* symbols.
        link_libs = baked_link_libs_stdlib + link_libs +
                    select({str(Label("@toolchains_llvm//toolchain/config:use_libunwind")): libunwind_link_flags, "//conditions:default": []}),
        opt_link_flags = opt_link_flags,
        unfiltered_compile_flags = unfiltered_compile_flags,
        coverage_compile_flags = coverage_compile_flags,
        coverage_link_flags = coverage_link_flags,
        # Mach-O linkers do not implement ELF's --start-lib/--end-lib protocol.
        supports_start_end_lib = False if target_os == "darwin" else supports_start_end_lib,
        builtin_sysroot = sysroot_path,
        extra_enabled_features = nomsan_feature_labels + [":" + name + "_module_map_home_cwd"] + cpp_modules_enabled_features + extra_enabled_features + sanitizer_runtime_features + darwin_thin_lto_features + darwin_legacy_features,
        extra_known_features = msan_feature_labels + extra_known_features,
    )
