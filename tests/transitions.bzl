"""Helper transitions for tests."""

# Copyright 2022 The Bazel Authors.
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

# This transition function sets `--features=per_object_debug_info` and
# `--fission` as well as the compilation mode.
#
# These three Bazel flags influence whether or not `.dwo` and `.dwp` are
# created.
load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_cc//cc:defs.bzl", "CcInfo", "DebugPackageInfo")

def _fission_transition_impl(settings, attr):
    features = settings["//command_line_option:features"]
    if "per_object_debug_info" in features:
        features.remove("per_object_debug_info")

    enable_per_object_debug_info = attr.per_object_debug_info
    if enable_per_object_debug_info:
        features.append("per_object_debug_info")

    compilation_mode = settings["//command_line_option:compilation_mode"]
    if attr.override_compilation_mode:
        compilation_mode = attr.override_compilation_mode

    return {
        "//command_line_option:compilation_mode": compilation_mode,
        "//command_line_option:fission": attr.fission,
        "//command_line_option:features": features,
    }

fission_transition = transition(
    implementation = _fission_transition_impl,
    inputs = [
        "//command_line_option:compilation_mode",
        "//command_line_option:features",
    ],
    outputs = [
        "//command_line_option:compilation_mode",
        "//command_line_option:features",
        "//command_line_option:fission",
    ],
)

def _dwp_file_impl(ctx):
    file = ctx.attr.name
    file = ctx.actions.declare_file(file)
    ctx.actions.symlink(
        output = file,
        target_file = ctx.attr.src[0][DebugPackageInfo].dwp_file,
    )

    return [DefaultInfo(files = depset([file]))]

dwp_file = rule(
    implementation = _dwp_file_impl,
    attrs = {
        "src": attr.label(
            cfg = fission_transition,
            mandatory = True,
            doc = "The actual target to build and grab the .dwp file from.",
            providers = [DebugPackageInfo],
        ),
        # NOTE: we should eventually be able to remove this (see #109).
        "per_object_debug_info": attr.bool(
            default = True,
        ),
        "fission": attr.string(
            default = "yes",
            values = ["yes", "no", "dbg", "fastbuild", "opt"],
        ),
        # NOTE: this should eventually not be necessary; see #109 for context
        # and also:
        #   - https://reviews.llvm.org/D80391
        #   - https://github.com/bazelbuild/bazel/issues/14038
        #   - https://github.com/bazelbuild/rules_cc/pull/115
        #
        # Essentially, we now need to specify `-g2` explicitly to generate
        # `.dwo` files.
        "override_compilation_mode": attr.string(
            default = "",
            mandatory = False,
            values = ["dbg", "fastbuild", "opt"],
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _transition_to_platform_transition_impl(_, attr):
    return {"//command_line_option:platforms": str(attr.platform)}

_transition_to_platform_transition = transition(
    implementation = _transition_to_platform_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:platforms"],
)

def _transition_library_to_platform_impl(ctx):
    return [
        ctx.attr.lib[0][CcInfo],
    ]

transition_library_to_platform = rule(
    implementation = _transition_library_to_platform_impl,
    attrs = {
        "lib": attr.label(mandatory = True, cfg = _transition_to_platform_transition),
        "platform": attr.label(mandatory = True),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _transition_binary_to_platform_impl(ctx):
    out = ctx.actions.declare_file(ctx.attr.name)
    ctx.actions.symlink(output = out, target_file = ctx.file.bin)
    return DefaultInfo(files = depset([out]))

transition_binary_to_platform = rule(
    implementation = _transition_binary_to_platform_impl,
    attrs = {
        "bin": attr.label(
            mandatory = True,
            allow_single_file = True,
            cfg = _transition_to_platform_transition,
        ),
        "platform": attr.label(mandatory = True),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

_FEATURES = "//command_line_option:features"

def _sanitizer_transition_impl(settings, attr):
    # Enable the requested sanitizers via `--features`, matching how sanitizers
    # are turned on in normal builds (rules_cc's stock asan/lsan/ubsan/tsan
    # features). Using a feature means Bazel resets it to `--host_features` in
    # the exec configuration, so build tools stay uninstrumented.
    features = [f for f in settings[_FEATURES] if f not in attr.sanitizers]
    return {_FEATURES: features + attr.sanitizers}

_sanitizer_transition = transition(
    implementation = _sanitizer_transition_impl,
    inputs = [_FEATURES],
    outputs = [_FEATURES],
)

def _sanitizer_test_impl(ctx):
    # Re-expose the (sanitizer-enabled) binary as this test's executable.
    exe = ctx.attr.src[0][DefaultInfo].files_to_run.executable
    out = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.symlink(output = out, target_file = exe, is_executable = True)
    return [DefaultInfo(
        executable = out,
        runfiles = ctx.attr.src[0][DefaultInfo].default_runfiles,
    )]

# Builds and runs `src` with the given sanitizers enabled via `--features`,
# exercising the sanitizer compile/link flags and runtime end to end. Used for
# asan/lsan/ubsan/tsan (msan needs an instrumented libc++). More than one sanitizer
# covers the combinations that must not produce an ambiguous select() match in
# the toolchain (see //toolchain/config:use_common_sanitizer).
sanitizer_test = rule(
    implementation = _sanitizer_test_impl,
    test = True,
    attrs = {
        "src": attr.label(mandatory = True, cfg = _sanitizer_transition),
        "sanitizers": attr.string_list(
            mandatory = True,
            allow_empty = False,
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)

def _msan_flags_test_impl(ctx):
    env = analysistest.begin(ctx)
    cpp_actions = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "CppCompile"
    ]
    asserts.true(env, len(cpp_actions) > 0, "expected a CppCompile action")
    argv = cpp_actions[0].argv
    asserts.true(
        env,
        "-fsanitize=memory" in argv,
        "expected -fsanitize=memory on the compile command line, got: %s" % argv,
    )
    asserts.true(
        env,
        [a for a in argv if "libcxx-msan" in a],
        "expected the instrumented libc++ include path on the compile command line, got: %s" % argv,
    )
    return analysistest.end(env)

# Analysis-only test: verifies the msan flags and instrumented-libc++ include
# path are wired into the C++ compile action. This does not link or run, so it
# does not require an actual instrumented libc++ build. msan is enabled through
# the `msan` cc_feature (--features=msan), so it is reset in the exec
# configuration and build tools stay uninstrumented.
msan_flags_test = analysistest.make(
    _msan_flags_test_impl,
    config_settings = {
        "//command_line_option:features": ["msan"],
    },
)

def _msan_c_flags_test_impl(ctx):
    env = analysistest.begin(ctx)
    compile_actions = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "CppCompile"
    ]
    asserts.equals(env, 1, len(compile_actions), "expected one C compile action")
    argv = compile_actions[0].argv
    asserts.true(
        env,
        "-fsanitize=memory" in argv,
        "expected -fsanitize=memory on the C compile command line, got: %s" % argv,
    )
    return analysistest.end(env)

# Regression test for C dependencies in an MSan build. C and C++ compilation
# use distinct rules_cc action names even though both actions have the
# CppCompile mnemonic.
msan_c_flags_test = analysistest.make(
    _msan_c_flags_test_impl,
    config_settings = {
        "//command_line_option:features": ["msan"],
    },
)

def _darwin_linker_test_impl(ctx):
    env = analysistest.begin(ctx)
    link_actions = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "CppLink"
    ]
    asserts.equals(env, 1, len(link_actions), "expected one C++ link action")
    action = link_actions[0]
    asserts.true(
        env,
        "-lm" not in action.argv,
        "Darwin links must not pass redundant -lm, got: %s" % action.argv,
    )
    asserts.true(
        env,
        "-static-libgcc" not in action.argv,
        "Darwin sanitizer links must not inherit Linux's -static-libgcc, got: %s" % action.argv,
    )
    asserts.true(
        env,
        not any(["--start-lib" in arg or "--end-lib" in arg for arg in action.argv]),
        "Darwin links must not receive ELF library-group flags: %s" % action.argv,
    )
    inputs = [file.path for file in action.inputs.to_list()]
    asserts.true(
        env,
        [path for path in inputs if path.endswith("/lib/libLTO.dylib")],
        "expected libLTO.dylib in the Darwin linker sandbox inputs, got: %s" % inputs,
    )
    return analysistest.end(env)

# Apple ld loads libLTO dynamically while linking LLVM bitcode. Keep the
# matching plugin in the sandbox and avoid Linux-specific -lm at the same time.
darwin_linker_test = analysistest.make(_darwin_linker_test_impl)

# Sanitizer runfiles enable static_link_cpp_runtimes. On Darwin this must not
# activate the Unix helper's Linux-only static_libgcc feature.
darwin_sanitizer_linker_test = analysistest.make(
    _darwin_linker_test_impl,
    config_settings = {"//command_line_option:features": ["asan"]},
)

def _darwin_archive_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    archives = [a for a in actions if a.mnemonic == "CppArchive"]
    asserts.equals(env, 1, len(archives), "expected one static-library action")
    for action in archives:
        asserts.true(env, "-o" in action.argv, "libtool needs -o: %s" % action.argv)
        asserts.true(env, "-static" in action.argv, "libtool needs -static: %s" % action.argv)
        asserts.true(env, "rcsD" not in action.argv, "libtool must not receive ELF ar arguments")
    return analysistest.end(env)

darwin_archive_test = analysistest.make(_darwin_archive_test_impl)

def _darwin_shared_library_test_impl(ctx):
    env = analysistest.begin(ctx)
    links = [a for a in analysistest.target_actions(env) if a.mnemonic == "CppLink"]
    asserts.equals(env, 1, len(links), "expected one shared-library action")
    for action in links:
        outputs = [file.basename for file in action.outputs.to_list()]
        asserts.true(env, "libdarwin_shared_library.dylib" in outputs, "Darwin shared libraries need .dylib names: %s" % outputs)
        asserts.true(env, not any(["-soname" in arg for arg in action.argv]), "Darwin must not receive ELF soname flags: %s" % action.argv)
    return analysistest.end(env)

darwin_shared_library_test = analysistest.make(_darwin_shared_library_test_impl)

def _sanitizer_combo_flags_test_impl(ctx):
    env = analysistest.begin(ctx)
    cpp_actions = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "CppCompile"
    ]
    asserts.true(env, len(cpp_actions) > 0, "expected a CppCompile action")
    argv = cpp_actions[0].argv
    for flag in ["-fsanitize=address", "-fsanitize=undefined"]:
        asserts.true(
            env,
            flag in argv,
            "expected %s on the compile command line, got: %s" % (flag, argv),
        )
    return analysistest.end(env)

# Analysis-only test for combined sanitizers. Its real job is to reach analysis
# at all: the use_asan/use_ubsan/use_tsan config_settings match `--features`, so
# they are not mutually exclusive, and a select() keying on more than one of
# them fails with "Illegal ambiguous match" as soon as two sanitizers are
# enabled together (#777). Because it only analyses, it runs on every platform,
# including macOS -- where the ambiguity hits the cc_toolchain's
# dynamic_runtime_lib rather than the toolchain config's link flags.
sanitizer_combo_flags_test = analysistest.make(
    _sanitizer_combo_flags_test_impl,
    config_settings = {
        "//command_line_option:features": ["asan", "ubsan"],
    },
)

def _stdlib_flags_test_impl(ctx):
    env = analysistest.begin(ctx)
    cpp_actions = [
        a
        for a in analysistest.target_actions(env)
        if a.mnemonic == "CppCompile"
    ]
    asserts.true(env, len(cpp_actions) > 0, "expected a CppCompile action")
    argv = cpp_actions[0].argv

    # -stdlib=libc++ only steers the C++ header search at compile time, so it is
    # unused -- and warns, -Wunused-command-line-argument, once per object --
    # whenever -nostdinc++ overrides that search. The two must therefore never
    # appear together on a compile command line. This invariant is
    # toolchain-agnostic, so the test is correct under whatever toolchain the
    # surrounding build selects: the libc++ configs no longer emit -stdlib=libc++
    # (the fix), builtin-libc++ emits -nostdinc++ but not -stdlib=libc++, and the
    # stdc++/sysroot toolchains (exercised by container tests) never emit
    # -stdlib=libc++ at all.
    asserts.true(
        env,
        not ("-stdlib=libc++" in argv and "-nostdinc++" in argv),
        "-stdlib=libc++ must not appear together with -nostdinc++ (it is unused " +
        "under -nostdinc++ and warns), got: %s" % argv,
    )
    return analysistest.end(env)

# Analysis-only test: the C++ compile command line must never carry both
# -stdlib=libc++ and -nostdinc++ (the redundant-flag combination that triggers
# -Wunused-command-line-argument). Toolchain-agnostic, so it is safe under
# //:all across the default builtin-libc++ toolchain and the stdc++/sysroot
# toolchains used by the container tests, on Linux and macOS.
stdlib_flags_test = analysistest.make(_stdlib_flags_test_impl)

# LLVM binaries that each file group must carry when the distribution has them,
# because its actions run them, and those it may also carry.
_GROUP_BINARIES = {
    "archiver": (["llvm-ar"], []),
    "assembler": (["clang"], ["llvm-as"]),
    "compiler": (["clang", "clang-scan-deps"], ["clang++", "clang-cpp"]),
    "dwp": (["llvm-dwp"], []),
    "linker": (["clang", "ld.lld"], ["clang++", "clang-cpp", "clang-scan-deps", "ld64.lld", "llvm-ar", "wasm-ld"]),
    "objcopy": (["llvm-objcopy"], []),
    "strip": (["llvm-strip"], []),
}

# all-files also carries the tools behind make variables and coverage, and the
# other wrapped tools.
_ALL_FILES_BINARIES = (
    ["llvm-cov", "llvm-nm", "llvm-objdump", "llvm-profdata"],
    ["clang-format", "clang-tidy", "clangd"],
)

def _check_binaries(env, group, files, llvm_bin, required, optional):
    binaries = [f.basename for f in files if f.dirname == llvm_bin[0].dirname]
    available = [f.basename for f in llvm_bin]
    asserts.equals(
        env,
        [],
        [b for b in required if b in available and b not in binaries],
        "binaries missing from {}-files".format(group),
    )
    asserts.equals(
        env,
        [],
        sorted([b for b in binaries if b not in required + optional]),
        "unrelated binaries in {}-files".format(group),
    )

def _toolchain_files_test_impl(ctx):
    env = analysistest.begin(ctx)
    all_files = analysistest.target_under_test(env)[DefaultInfo].files.to_list()
    all_paths = {f.path: None for f in all_files}
    all_required, all_optional = _ALL_FILES_BINARIES
    for target, group in ctx.attr.groups.items():
        files = target[DefaultInfo].files.to_list()
        paths = {f.path: None for f in files}
        asserts.equals(
            env,
            [],
            [f.path for f in ctx.files.runtime_libraries if f.path not in paths],
            "runtime libraries missing from {}-files".format(group),
        )
        asserts.equals(
            env,
            [],
            [f.path for f in files if f.path not in all_paths],
            "files of {}-files missing from all-files".format(group),
        )
        required, optional = _GROUP_BINARIES[group]
        _check_binaries(env, group, files, ctx.files.llvm_bin, required, optional)
        all_required = all_required + required
        all_optional = all_optional + optional
    _check_binaries(env, "all", all_files, ctx.files.llvm_bin, all_required, all_optional)
    return analysistest.end(env)

_toolchain_files_test = analysistest.make(
    _toolchain_files_test_impl,
    attrs = {
        "groups": attr.label_keyed_string_dict(),
        "llvm_bin": attr.label(allow_files = True),
        "runtime_libraries": attr.label(allow_files = True),
    },
)

def toolchain_files_test(name, toolchain, suffix, **kwargs):
    """Checks the LLVM binaries and libraries in a toolchain's file groups.

    Each action-specific group must carry the binaries its actions run, the
    libraries those binaries load, and no other binaries; all-files must be a
    superset of them.

    Args:
      name: The test name.
      toolchain: The toolchain repository, e.g. "@llvm_toolchain". Its LLVM
        distribution is the repository with the "_llvm" suffix.
      suffix: The file groups' suffix, e.g. "x86_64-linux".
      **kwargs: Common test attributes.
    """
    _toolchain_files_test(
        name = name,
        target_under_test = "{}//:all-files-{}".format(toolchain, suffix),
        groups = {
            "{}//:{}-files-{}".format(toolchain, group, suffix): group
            for group in _GROUP_BINARIES
        },
        llvm_bin = "{}_llvm//:bin".format(toolchain),
        runtime_libraries = "{}_llvm//:runtime_shared_libraries".format(toolchain),
        **kwargs
    )

def _sysroot_layout_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    compile_argv = [a.argv for a in actions if a.mnemonic == "CppCompile"]
    link_argv = [a.argv for a in actions if a.mnemonic == "CppLink"]
    asserts.true(env, compile_argv and link_argv, "expected CppCompile and CppLink actions")

    sysroot = "buildroot_sysroot"
    include = sysroot + "/usr/include/c++/14/aarch64-buildroot-linux-gnu"
    asserts.true(
        env,
        [arg for arg in compile_argv[0] if arg.endswith(include)],
        "expected an include of %s, got: %s" % (include, compile_argv[0]),
    )

    # The gcc runtime is under the plain target triple, not the multiarch one.
    gcc_lib = sysroot + "/usr/lib/gcc/aarch64-linux-gnu/14"
    asserts.true(
        env,
        [arg for arg in link_argv[0] if arg.startswith("-L") and arg.endswith(gcc_lib)],
        "expected -L...%s, got: %s" % (gcc_lib, link_argv[0]),
    )
    return analysistest.end(env)

# Checks layout templates against a stub Buildroot sysroot.  Clears
# --extra_toolchains so a toolchain from run_tests.sh -t can't take its place.
sysroot_layout_test = analysistest.make(
    _sysroot_layout_test_impl,
    config_settings = {
        "//command_line_option:extra_toolchains": [],
        "//command_line_option:platforms": str(Label("//buildroot_sysroot:platform")),
    },
)
