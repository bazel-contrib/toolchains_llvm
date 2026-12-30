# Copyright 2018 The Bazel Authors.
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

load("@bazel_features//:features.bzl", "bazel_features")
load("@mboworks_bzl//bzl/paths:paths.bzl", "paths")
load(
    "//toolchain:aliases.bzl",
    _aliased_libs = "aliased_libs",
    _aliased_tools = "aliased_tools",
    _optional_aliased_tools = "optional_aliased_tools",
)
load(
    "//toolchain/internal:common.bzl",
    _arch = "arch",
    _arch_from_rctx = "arch_from_rctx",
    _canonical_dir_path = "canonical_dir_path",
    _check_os_arch_keys = "check_os_arch_keys",
    _exec_os_arch_dict_value = "exec_os_arch_dict_value",
    _is_absolute_path = "is_absolute_path",
    _is_standalone_arch = "is_standalone_arch",
    _list_to_string = "list_to_string",
    _optional_toolchain_tools = "optional_toolchain_tools",
    _os = "os",
    _os_arch_pair = "os_arch_pair",
    _os_bzl = "os_bzl",
    _os_from_rctx = "os_from_rctx",
    _pkg_path_from_label = "pkg_path_from_label",
    _platform_is_supported = "platform_is_supported",
    _supported_no_sysroot_targets = "SUPPORTED_NO_SYSROOT_TARGETS",
    _supported_targets = "SUPPORTED_TARGETS",
    _toolchain_tools = "toolchain_tools",
)
load("//toolchain/internal:distribution_metadata.bzl", "catalogue_target_roots")
load(
    "//toolchain/internal:linker_distributions.bzl",
    _llvm_23_macos_uses_bundled_linker = "llvm_23_macos_uses_bundled_linker",
)
load(
    "//toolchain/internal:llvm_distributions.bzl",
    _required_llvm_version_rctx = "required_llvm_version_rctx",
)
load("//toolchain/internal:runtime_distributions.bzl", "runtime_entries", "runtime_package")
load(
    "//toolchain/internal:sysroot.bzl",
    _default_sysroot_path = "default_sysroot_path",
    _native_runtime_sysroot = "native_runtime_sysroot",
    _sysroot_paths_dict = "sysroot_paths_dict",
)
load("//toolchain/internal:target_triples.bzl", "select_target_stdlib", "target_sysroot_tuple", "target_triple_error")

def _detect_gcc_cxx_headers(rctx, sysroot_path, target_system_name):
    """Detect GCC C++ header directories in a sysroot.

    When using libstdc++ with a sysroot, clang needs to know where the GCC C++
    headers are located. This function auto-detects these paths by scanning
    the sysroot for installed GCC versions.

    Args:
        rctx: Repository context.
        sysroot_path: Path to the sysroot (absolute or relative).
        target_system_name: Target triple (e.g., x86_64-unknown-linux-gnu).

    Returns:
        List of C++ include directory paths relative to the sysroot root.
    """
    include_dirs = []

    # For non-absolute paths (Bazel labels), we can't inspect the filesystem
    # during repository rule execution. Return empty and let users specify
    # additional include dirs manually via cxx_builtin_include_directories.
    if not _is_absolute_path(sysroot_path):
        return include_dirs

    # GCC-style tuples omit the vendor. An optional object-format suffix is
    # not the environment: linux-musl-elf must not become linux-elf.
    gnu_triple = target_sysroot_tuple(target_system_name)

    # Check for GCC C++ headers in common locations
    # Modern distros (Debian 10+, Ubuntu 18.04+): /usr/include/c++/<version>
    cxx_include_path = rctx.path(paths.join(sysroot_path, "usr/include/c++"))
    if cxx_include_path.exists:
        # Find GCC version directories (e.g., "14", "13", "12")
        for entry in cxx_include_path.readdir():
            version = entry.basename

            # Add main C++ headers
            include_dirs.append(paths.join("/usr/include/c++", version))

            # Add target-specific headers (for multi-arch)
            include_dirs.append(paths.join("/usr/include", gnu_triple, "c++", version))

            # Add backward compatibility headers
            include_dirs.append(paths.join("/usr/include/c++", version, "backward"))

    # Also check traditional GCC installation path: /usr/lib/gcc/<triple>/<version>/...
    # This is the layout used by older distros and Chromium sysroots
    gcc_lib_path = rctx.path(paths.join(sysroot_path, "usr/lib/gcc", gnu_triple))
    if gcc_lib_path.exists:
        for entry in gcc_lib_path.readdir():
            version = entry.basename

            # Traditional GCC include path structure uses relative paths from gcc lib dir
            # e.g., /usr/lib/gcc/x86_64-linux-gnu/6/../../../../include/c++/6
            # which resolves to /usr/include/c++/6
            base = paths.join("/usr/lib/gcc", gnu_triple, version)
            include_dirs.append(paths.join(base, "../../../../include/c++", version))
            include_dirs.append(paths.join(base, "../../../../include", gnu_triple, "c++", version))
            include_dirs.append(paths.join(base, "../../../../include/c++", version, "backward"))

    return include_dirs

def _empty_repository(rctx):
    # A fallback may be unavailable on this execution platform while an
    # override explicitly supplies a distribution or another execution platform.
    registrations = _variant_registrations(rctx, {}, {})
    rctx.file("BUILD.bazel", "exports_files([\"toolchain_manifest.json\"])\n" + registrations)
    rctx.file("toolchain_manifest.json", json.encode(dict(registrations = [], libcxx_modules = False)))

def _join(path1, path2):
    if path1:
        return paths.join(path1, path2.lstrip("/"))
    else:
        return path2

def _is_absolute(path):
    return path[0] == "/" and (len(path) == 1 or path[1] != "/")

def _read_distribution_metadata(rctx, root):
    path = rctx.path(root) if _is_absolute_path(root) else rctx.path(Label(root + ":BUILD.bazel")).dirname
    metadata = path.get_child("distribution_metadata.json")
    return json.decode(rctx.read(metadata)) if metadata.exists else {}

def llvm_config_impl(rctx):
    # When `target_toolchain_roots` is not explicitly set, default it to
    # `toolchain_roots` so the per-target dict lookups in `cc_toolchain_config_info`
    # still find the right roots. Keeping this in the rule impl (rather than the
    # macro) lets us tell "unset" apart from "explicitly set".
    target_toolchain_roots = rctx.attr.target_toolchain_roots or rctx.attr.toolchain_roots
    if rctx.attr.feature_base_llvm and not target_toolchain_roots:
        target_toolchain_roots = {"": str(rctx.attr.feature_base_llvm).rsplit(":", 1)[0]}

    _check_os_arch_keys(rctx.attr.toolchain_roots)
    _check_os_arch_keys(target_toolchain_roots)
    _check_os_arch_keys(rctx.attr.sysroot)
    _check_os_arch_keys(rctx.attr.cxx_builtin_include_directories)
    _check_os_arch_keys(rctx.attr.extra_exec_compatible_with)
    _check_os_arch_keys(rctx.attr.extra_target_compatible_with)
    _check_os_arch_keys(rctx.attr.stdlib)
    for target in rctx.attr.libc_overlay:
        if target not in ["linux-x86_64", "linux-aarch64"]:
            fail("libc_overlay requires linux-x86_64 or linux-aarch64, got '{}'".format(target))
        if _dict_value(rctx.attr.stdlib, target) == "none":
            fail("libc_overlay needs a system libc and cannot be used with stdlib = 'none' for " + target)
    _check_os_arch_keys(rctx.attr.linker)
    _check_os_arch_keys(rctx.attr.linker_versions)
    _check_os_arch_keys(rctx.attr.target_system_name)

    os = _os(rctx)
    if not _platform_is_supported(rctx):
        _empty_repository(rctx)
        return None
    arch = _arch(rctx)

    if rctx.attr.feature_base_llvm:
        toolchain_root = str(rctx.attr.feature_base_llvm).rsplit(":", 1)[0]
    elif not rctx.attr.toolchain_roots:
        toolchain_root = "@@%s_llvm//" % rctx.attr.name
    else:
        _, toolchain_root = _exec_os_arch_dict_value(rctx, "toolchain_roots")

    if not toolchain_root:
        fail("LLVM toolchain root missing for ({}, {})".format(os, arch))
    llvm_version = _required_llvm_version_rctx(rctx)
    if not llvm_version:
        # LLVM version missing for (os, arch)
        _empty_repository(rctx)
        return None
    if os == "darwin" and _llvm_23_macos_uses_bundled_linker(llvm_version, rctx.attr.linker):
        print("\nWARNING: The macOS linker bundled with LLVM 23 before 23.1.3 cannot parse current SDK TAPI files. Use LLVM 23.1.3 or later, or override Darwin targets with linker = {\"darwin-aarch64\": \"auto\", \"darwin-x86_64\": \"auto\"}.")  # buildifier: disable=print
    use_absolute_paths_llvm = rctx.attr.absolute_paths
    use_absolute_paths_sysroot = use_absolute_paths_llvm

    # Check if the toolchain root is a system path.
    system_llvm = _is_absolute_path(toolchain_root)
    if system_llvm:
        use_absolute_paths_llvm = True

    # Fetching a downloaded LLVM here would download it for every build that
    # registers this toolchain, including those that never select it.
    if rctx.attr.distribution_metadata:
        distribution_metadata = json.decode(rctx.read(rctx.attr.distribution_metadata))
    else:
        distribution_metadata = _read_distribution_metadata(rctx, toolchain_root)
    standalone = runtime_entries(rctx)
    runtime_repositories = {target: str(label).rsplit(":", 1)[0] for label, target in rctx.attr.catalogue_runtime_roots.items()}
    target_toolchain_roots = catalogue_target_roots(
        distribution_metadata,
        runtime_repositories,
        target_toolchain_roots,
        rctx.attr.target_toolchain_roots,
        _os_arch_pair(os, arch),
        rctx.attr.sysroot,
        standalone,
    )
    sysroots = dict(rctx.attr.sysroot)
    catalogue_runtimes = distribution_metadata.get("target_runtimes", {})
    target_distribution_metadata = {}
    for target, root in target_toolchain_roots.items():
        if target in standalone and root == runtime_repositories.get(target):
            # Use the pin for analysis. Reading files in a runtime repository
            # here would download every inactive feature override.
            triple = _dict_value(rctx.attr.target_system_name, target)
            target_distribution_metadata[target] = runtime_package(standalone[target], target, llvm_version, triple)

            if target == _os_arch_pair(os, arch):
                native_sysroot = _native_runtime_sysroot(rctx.attr, arch, standalone[target])
                if native_sysroot:
                    sysroots[target] = native_sysroot
        elif target in catalogue_runtimes and root == runtime_repositories.get(target):
            target_distribution_metadata[target] = dict(catalogue_runtimes[target], target = target)
        else:
            metadata = distribution_metadata if root == toolchain_root else _read_distribution_metadata(rctx, root)

            # An explicit root may reuse a standalone runtime from another
            # toolchain. Check its pin against this compiler and target too.
            if "standalone_runtime" in metadata:
                pair = target or metadata["target"]
                triple = _dict_value(rctx.attr.target_system_name, pair)
                metadata = runtime_package(metadata["standalone_runtime"], pair, llvm_version, triple)
            target_distribution_metadata[target] = metadata

    # Make sure the toolchain root and target toolchain roots either are both absolute or both not.
    for target_toolchain_root in target_toolchain_roots.values():
        if _is_absolute(toolchain_root) != _is_absolute(target_toolchain_root):
            fail("Host and target toolchain roots must both be absolute or not")

    # Ensure invalid target_system_name values are not present.
    for pair, triple in rctx.attr.target_system_name.items():
        error = target_triple_error(pair, triple)
        if error:
            fail(error)

    # Compute the repo paths for each of the target toolchains.
    target_llvm_repo_paths = {}
    toolchain_path_prefix = None
    if use_absolute_paths_llvm:
        if _is_absolute_path(toolchain_root):
            toolchain_path_prefix = _canonical_dir_path(toolchain_root)
        else:
            llvm_repo_label = Label(toolchain_root + ":BUILD.bazel")  # Exact target does not matter.
            toolchain_path_prefix = _canonical_dir_path(str(rctx.path(llvm_repo_label).dirname))
        for a_key in target_toolchain_roots:
            target_toolchain_root = target_toolchain_roots[a_key]
            if _is_absolute_path(target_toolchain_root):
                target_llvm_repo_paths[a_key] = _canonical_dir_path(target_toolchain_root)
            else:
                target_llvm_repo_label = Label(target_toolchain_root + ":BUILD.bazel")
                target_llvm_repo_paths[a_key] = _canonical_dir_path(str(rctx.path(target_llvm_repo_label).dirname))
    else:
        for a_key in target_toolchain_roots:
            target_llvm_repo_label = Label(target_toolchain_roots[a_key] + ":BUILD.bazel")
            target_llvm_repo_paths[a_key] = _pkg_path_from_label(target_llvm_repo_label)

    # Paths for LLVM distribution:
    if system_llvm:
        llvm_dist_path_prefix = _canonical_dir_path(toolchain_root)
    else:
        llvm_dist_label = Label(toolchain_root + ":BUILD.bazel")  # Exact target does not matter.
        if use_absolute_paths_llvm:
            llvm_dist_path_prefix = _canonical_dir_path(str(rctx.path(llvm_dist_label).dirname))
        else:
            llvm_dist_path_prefix = _pkg_path_from_label(llvm_dist_label)

    if not toolchain_path_prefix:
        toolchain_path_prefix = llvm_dist_path_prefix

    if os == "darwin":
        cc_wrapper_tpl = rctx.attr._darwin_cc_wrapper_sh_tpl
    else:
        cc_wrapper_tpl = rctx.attr._cc_wrapper_sh_tpl

    tool_inputs = []
    tool_libraries = []
    if not use_absolute_paths_llvm:
        llvm_dist_rel_path = _canonical_dir_path(paths.join("../..", llvm_dist_path_prefix))
        llvm_dist_label_prefix = toolchain_root + ":"

        # tools can only be defined as absolute paths or in a subdirectory of
        # config_repo_path, because their paths are relative to the package
        # defining cc_toolchain, and cannot contain '..'.
        # https://github.com/bazelbuild/bazel/issues/7746.  To work around
        # this, we generate wrappers under the package so that the tools
        # can be called with normalized relative paths. For clang,
        # using a path with symlinks interferes with the header file
        # inclusion validation checks, because clang frontend will infer the
        # InstalledDir to be the symlinked path, and will look for header files
        # in the symlinked path, but that seems to fail the inclusion
        # validation check. So we always use a cc_wrapper (which is called
        # through a normalized relative path), and then call clang with the not
        # symlinked path from the wrapper.
        #
        # Auxiliary tools use the same wrapper: Bazel dereferences repository
        # symlinks when preparing remote inputs. The resulting executables would
        # live in this config repo, breaking their $ORIGIN-relative library
        # lookup. The wrapper executes them from the original LLVM installation.
        wrapper_bin_prefix = "bin/"
        tools_path_prefix = "bin/"

        # A downloaded LLVM reports which optional tools it has in its own
        # package, so that they need not be looked up, which would download it.
        if rctx.attr.toolchain_roots:
            llvm_bin = rctx.path(Label(toolchain_root + ":BUILD.bazel")).dirname.get_child("bin")
            optional_tools = []
        else:
            llvm_bin = None
            optional_tools = _optional_toolchain_tools

        # Do not add Darwin-only inputs to ordinary Linux toolchains just
        # because the archive happens to ship the cross-archiver.
        tools = _toolchain_tools(os, llvm_bin, darwin_target = any([target.startswith("darwin-") for target in rctx.attr.sysroot]))
        for tool_name, wrapper_name in tools.items():
            rctx.template(
                paths.join(tools_path_prefix, wrapper_name),
                cc_wrapper_tpl,
                {
                    "%{toolchain_path_prefix}": llvm_dist_path_prefix,
                    "%{tool_name}": tool_name,
                },
            )

            # Cross-Darwin libtool is declared by Darwin's ar_files below,
            # not by every native Linux action/all_files group.
            if tool_name not in optional_tools and (os == "darwin" or tool_name != "llvm-libtool-darwin"):
                tool_inputs.append(llvm_dist_label_prefix + "bin/" + tool_name)
        if optional_tools:
            tool_inputs.append(llvm_dist_label_prefix + "optional_tools")
        if not rctx.attr.toolchain_roots:
            tool_libraries.append(llvm_dist_label_prefix + "runtime_shared_libraries")
        symlinked_tools_str = "".join([
            "\n" + (" " * 8) + "\"" + paths.join(tools_path_prefix, wrapper_name) + "\","
            for wrapper_name in tools.values()
        ])
    else:
        llvm_dist_rel_path = llvm_dist_path_prefix
        llvm_bin = rctx.path(llvm_dist_path_prefix).get_child("bin")
        llvm_dist_label_prefix = llvm_dist_path_prefix

        # Path to individual tool binaries.
        # No symlinking necessary when using absolute paths.
        wrapper_bin_prefix = "bin/"
        tools_path_prefix = paths.ensure_trailing_slash(paths.join(llvm_dist_path_prefix, "bin"))
        symlinked_tools_str = ""

    linker_paths = {}
    if rctx.attr.linker_repository:
        manifest_path = rctx.path(rctx.attr.linker_repository)
        for reference, entry in json.decode(rctx.read(manifest_path)).items():
            source = entry["path"]
            linker_paths[reference] = struct(
                features = entry.get("linker_features", []),
                name = source.split("/")[-1],
                source = manifest_path.dirname.get_child(source),
            )

    sysroot_paths_dict, sysroot_labels_dict = _sysroot_paths_dict(
        rctx,
        sysroots,
        use_absolute_paths_sysroot,
    )

    runtime_exports = {}
    for label, target in rctx.attr.catalogue_runtime_exports.items():
        root = _dict_value(target_toolchain_roots, target, toolchain_root)
        if ((target in standalone and root == runtime_repositories.get(target)) or
            (target == "darwin-aarch64" and distribution_metadata.get("darwin_runtime") and root == toolchain_root)):
            runtime_exports[target] = str(label).rsplit(":", 1)[0]

    toolchain_info = struct(
        runtime_exports = runtime_exports,
        distribution_metadata = distribution_metadata,
        target_distribution_metadata = target_distribution_metadata,
        os = os,
        arch = arch,
        llvm_dist_label_prefix = llvm_dist_label_prefix,
        llvm_dist_path_prefix = llvm_dist_path_prefix,
        tools_path_prefix = tools_path_prefix,
        wrapper_bin_prefix = wrapper_bin_prefix,
        sysroot_paths_dict = sysroot_paths_dict,
        sysroot_labels_dict = sysroot_labels_dict,
        multiarch_dict = rctx.attr.multiarch,
        cxx_include_layout_dict = rctx.attr.cxx_include_layout,
        libstdcxx_include_dirs_dict = rctx.attr.libstdcxx_include_dirs,
        gcc_lib_dirs_dict = rctx.attr.gcc_lib_dirs,
        gcc_crt_dirs_dict = rctx.attr.gcc_crt_dirs,
        target_settings_dict = rctx.attr.target_settings,
        additional_include_dirs_dict = rctx.attr.cxx_builtin_include_directories,
        stdlib_dict = rctx.attr.stdlib,
        libc_overlay = rctx.attr.libc_overlay,
        target_system_name_dict = rctx.attr.target_system_name,
        c_standard_dict = rctx.attr.c_standard,
        cxx_standard_dict = rctx.attr.cxx_standard,
        compile_flags_dict = rctx.attr.compile_flags,
        conly_flags_dict = rctx.attr.conly_flags,
        cxx_flags_dict = rctx.attr.cxx_flags,
        link_flags_dict = rctx.attr.link_flags,
        linker_dict = rctx.attr.linker,
        linker_versions_dict = rctx.attr.linker_versions,
        linker_paths = linker_paths,
        archive_flags_dict = rctx.attr.archive_flags,
        link_libs_dict = rctx.attr.link_libs,
        fastbuild_compile_flags_dict = rctx.attr.fastbuild_compile_flags,
        opt_compile_flags_dict = rctx.attr.opt_compile_flags,
        opt_link_flags_dict = rctx.attr.opt_link_flags,
        dbg_compile_flags_dict = rctx.attr.dbg_compile_flags,
        coverage_compile_flags_dict = rctx.attr.coverage_compile_flags,
        coverage_link_flags_dict = rctx.attr.coverage_link_flags,
        target_toolchain_path_prefixes_dict = target_llvm_repo_paths,
        target_toolchain_roots_dict = target_toolchain_roots,
        toolchain_path_prefix = toolchain_path_prefix,
        toolchain_root = toolchain_root,
        unfiltered_compile_flags_dict = rctx.attr.unfiltered_compile_flags,
        llvm_version = llvm_version,
        extra_compiler_files = rctx.attr.extra_compiler_files,
        extra_linker_files = rctx.attr.extra_linker_files,
        extra_compiler_files_dict = rctx.attr.extra_compiler_files_dict,
        extra_linker_files_dict = rctx.attr.extra_linker_files_dict,
        extra_exec_compatible_with = rctx.attr.extra_exec_compatible_with,
        extra_target_compatible_with = rctx.attr.extra_target_compatible_with,
        extra_compile_flags_dict = rctx.attr.extra_compile_flags,
        extra_cxx_flags_dict = rctx.attr.extra_cxx_flags,
        extra_link_flags_dict = rctx.attr.extra_link_flags,
        extra_archive_flags_dict = rctx.attr.extra_archive_flags,
        extra_link_libs_dict = rctx.attr.extra_link_libs,
        extra_opt_compile_flags_dict = rctx.attr.extra_opt_compile_flags,
        extra_opt_link_flags_dict = rctx.attr.extra_opt_link_flags,
        extra_dbg_compile_flags_dict = rctx.attr.extra_dbg_compile_flags,
        extra_coverage_compile_flags_dict = rctx.attr.extra_coverage_compile_flags,
        extra_coverage_link_flags_dict = rctx.attr.extra_coverage_link_flags,
        extra_unfiltered_compile_flags_dict = rctx.attr.extra_unfiltered_compile_flags,
        extra_known_features = rctx.attr.extra_known_features,
        extra_enabled_features = rctx.attr.extra_enabled_features,
    )
    exec_dl_ext = "dylib" if os == "darwin" else "so"
    cc_toolchains_str, manifest = _cc_toolchains_str(
        rctx,
        toolchain_info,
        use_absolute_paths_llvm,
    )
    rctx.file("toolchain_manifest.json", json.encode(manifest))

    convenience_targets_str = _convenience_targets_str(
        rctx,
        use_absolute_paths_llvm,
        llvm_dist_rel_path,
        llvm_dist_label_prefix,
        exec_dl_ext,
        llvm_bin,
    )

    # BUILD file with all the generated toolchain definitions.
    rctx.template(
        "BUILD.bazel",
        rctx.attr._build_toolchain_tpl,
        {
            "%{cc_toolchain_config_bzl}": str(rctx.attr._cc_toolchain_config_bzl),
            "%{cc_toolchains}": cc_toolchains_str,
            "%{symlinked_tools}": symlinked_tools_str,
            "%{tool_inputs}": ", ".join([repr(label) for label in tool_inputs]),
            "%{tool_libraries}": ", ".join([repr(label) for label in tool_libraries]),
            "%{tools_dir}": wrapper_bin_prefix.removesuffix("/"),
            "%{convenience_targets}": convenience_targets_str,
        },
    )

    # Enable the compiler-specific handling in the shared wrapper template.
    rctx.template(
        "bin/cc_wrapper.sh",
        cc_wrapper_tpl,
        {
            "%{toolchain_path_prefix}": llvm_dist_path_prefix,
            "%{tool_name}": "clang",
        },
    )
    rctx.template(
        "bin/cpp_module_deps_scanner.sh",
        rctx.attr._cpp_module_deps_scanner_sh_tpl,
        {
            "%{toolchain_path_prefix}": llvm_dist_path_prefix,
        },
    )

    if hasattr(rctx, "repo_metadata"):
        return rctx.repo_metadata(reproducible = True)
    else:
        return None

def _cc_toolchains_str(
        rctx,
        toolchain_info,
        use_absolute_paths_llvm):
    # Since all the toolchains rely on downloading the right LLVM toolchain for
    # the host architecture, we don't need to explicitly specify
    # `exec_compatible_with` attribute. If the host and execution platform are
    # not the same, then host auto-detection based LLVM download does not work
    # and the user has to explicitly specify the distribution of LLVM they
    # want.

    # Note that for cross-compiling, the toolchain configuration will need
    # appropriate sysroots. A recommended approach is to configure two
    # `llvm_toolchain` repos, one without sysroots (for easy single platform
    # builds) and register this one, and one with sysroots and provide
    # `--extra_toolchains` flag when cross-compiling.

    cc_toolchains_str = ""
    registrations = []
    module_roots = {}
    export_roots = {}
    for (target_os, target_arch) in _supported_targets:
        if _is_standalone_arch(target_os, target_arch):
            suffix = target_arch
        else:
            suffix = "{}-{}".format(target_arch, target_os)
        cc_toolchain_str = _cc_toolchain_str(
            rctx,
            suffix,
            target_os,
            target_arch,
            toolchain_info,
            use_absolute_paths_llvm,
        )
        if cc_toolchain_str:
            cc_toolchains_str = cc_toolchains_str + cc_toolchain_str
            registration = _toolchain_registration(rctx, suffix, target_os, target_arch, toolchain_info)
            registrations.append(registration)
            pair = _os_arch_pair(target_os, target_arch)
            metadata = _runtime_metadata(toolchain_info, pair)
            root = _target_root(toolchain_info, pair)

            # Filesystem roots supply headers and archives, but cannot
            # serve as Bazel labels for the standard module interfaces.
            has_modules = (
                bazel_features.cc.cc_toolchain_has_generate_modmap and
                not _is_absolute_path(root) and
                metadata.get("compiler_rt_version") and
                pair in metadata["runtime_requirements"]["targets"]
            )
            if has_modules or pair in toolchain_info.runtime_exports:
                # Match OS as well as CPU, just like the toolchain.
                condition = "runtime-platform-" + suffix
                cc_toolchains_str += '\nconfig_setting(name = "{}", constraint_values = {})\n'.format(
                    condition,
                    repr(registration["target_compatible_with"]),
                )
                if has_modules:
                    module_roots[":" + condition] = root
                if pair in toolchain_info.runtime_exports:
                    export_roots[":" + condition] = toolchain_info.runtime_exports[pair]

    cc_toolchains_str += _variant_registrations(rctx, module_roots, export_roots)
    return cc_toolchains_str, dict(
        registrations = registrations,
        libcxx_modules = bool(module_roots),
        runtime_export = bool(export_roots),
    )

def _runtime_aliases(rctx, roots, feature_variants, names, description):
    # Mirror the toolchain's feature selection before selecting a platform.
    result = ""
    for name in names:
        variants = {}
        if roots:
            platforms = {condition: root + ":" + name for condition, root in roots.items()}
            local = name + "_default" if rctx.attr.feature_variants else name
            result += '\nalias(name = "{}", actual = select({}, no_match_error = "No {} for the selected target platform"), tags = ["manual"])\n'.format(local, repr(platforms), description)
            if rctx.attr.feature_variants:
                variants[str(rctx.attr.feature_condition)] = ":" + local
        if rctx.attr.feature_variants:
            for index, manifest in feature_variants.items():
                condition = rctx.attr.feature_condition.same_package_label("variant_" + str(index))
                variants[str(condition)] = str(manifest.same_package_label(name))
            result += '\nalias(name = "{}", actual = select({}), tags = ["manual"], visibility = ["//visibility:public"])\n'.format(name, repr(variants))
    return result

def _variant_registrations(rctx, module_roots, export_roots):
    registrations = ""
    module_variants = {}
    export_variants = {}
    for index, manifest in enumerate(rctx.attr.feature_variants):
        data = json.decode(rctx.read(manifest))
        if data.get("runtime_export"):
            export_variants[index] = manifest
        if data["libcxx_modules"]:
            module_variants[index] = manifest
        for registration in data["registrations"]:
            name = "feature-{}-{}".format(index, registration["name"])
            registration["name"] = name
            registrations += _registration_str(registration)
    if module_roots or module_variants:
        registrations += _runtime_aliases(rctx, module_roots, module_variants, ["std", "std_compat"], "libc++ modules")
    if export_roots or export_variants:
        registrations += _runtime_aliases(rctx, export_roots, export_variants, ["export_runtime"], "runtime archive")
    return registrations

def _toolchain_registration(rctx, suffix, target_os, target_arch, toolchain_info):
    target_pair = _os_arch_pair(target_os, target_arch)
    settings = _dict_value(toolchain_info.target_settings_dict, target_pair, [])
    if rctx.attr.feature_condition:
        settings = settings + [str(rctx.attr.feature_condition)]
    if _has_distribution_requirements(toolchain_info, target_pair):
        settings = settings + ["@@{}//:distribution-compatible-{}".format(rctx.name, suffix)]
    return {
        "name": "cc-toolchain-" + suffix,
        "exec_compatible_with": [
            str(Label("@platforms//cpu:" + toolchain_info.arch)),
            str(Label("@platforms//os:" + _os_bzl(toolchain_info.os))),
        ] + toolchain_info.extra_exec_compatible_with.get(target_pair, []) + toolchain_info.extra_exec_compatible_with.get("", []),
        "target_compatible_with": [
            str(Label("@platforms//cpu:" + target_arch)),
            str(Label("@platforms//os:" + _os_bzl(target_os))),
        ] + toolchain_info.extra_target_compatible_with.get(target_pair, []) + toolchain_info.extra_target_compatible_with.get("", []),
        "target_settings": settings,
        "toolchain": "@@{}//:cc-clang-{}".format(rctx.name, suffix),
        "toolchain_type": "@bazel_tools//tools/cpp:toolchain_type",
    }

def _registration_str(registration):
    return "\ntoolchain(\n" + "".join(["    {} = {},\n".format(key, repr(value)) for key, value in registration.items()]) + ")\n"

# Gets a value from the dict for the target pair, falling back to an empty
# key, if present.  Bazel 4.* doesn't support nested starlark functions, so
# we cannot simplify _dict_value() by defining it as a nested function.
def _dict_value(d, target_pair, default = None):
    return d.get(target_pair, d.get("", default))

def _runtime_metadata(toolchain_info, target_pair):
    return _dict_value(toolchain_info.target_distribution_metadata, target_pair, toolchain_info.distribution_metadata)

def _target_root(toolchain_info, target_pair):
    return _dict_value(toolchain_info.target_toolchain_roots_dict, target_pair, toolchain_info.toolchain_root)

def _has_distribution_requirements(toolchain_info, target_pair):
    return toolchain_info.distribution_metadata.get("requirements") or _runtime_metadata(toolchain_info, target_pair).get("runtime_requirements")

def _native_linker(rctx, exec_os):
    """Resolve the execution platform's native linker."""
    if exec_os == "darwin":
        xcrun = rctx.which("xcrun")
        if not xcrun:
            fail("linker selection 'auto' requires xcrun on Darwin")
        result = rctx.execute([xcrun, "--find", "ld"], quiet = True)
        if result.return_code:
            fail("linker selection 'auto' could not resolve the Darwin linker with xcrun: {}".format(result.stderr.strip()))
        linker = result.stdout.strip()
        if not linker:
            fail("linker selection 'auto' received an empty linker path from xcrun")
        return linker
    if exec_os == "linux":
        linker = rctx.which("ld")
        if not linker:
            fail("linker selection 'auto' could not find ld on PATH")
        return str(linker)
    fail("linker selection 'auto' is not supported on the {} execution platform".format(exec_os))

def _linker_descriptor(rctx, selection, version, linker_paths, exec_os, target_os):
    """Return the linker path and capabilities for a configured selection."""
    if not selection:
        if version:
            fail("linker version '{}' has no linker selection".format(version))
        return struct(
            file = "",
            path = "",
            supports_start_end_lib = True,
        )

    if selection == "auto":
        if exec_os != target_os:
            fail("linker selection 'auto' requires matching execution and target operating systems, got {} -> {}".format(exec_os, target_os))
        selection = _native_linker(rctx, exec_os)
    elif not _is_absolute_path(selection):
        reference = "{}@{}".format(selection, version) if version else selection
        linker_info = linker_paths.get(reference)
        if not linker_info:
            if exec_os != target_os:
                return None
            fail("catalogued linker '{}' was not materialized".format(reference))

        # mold dispatches on argv[0]. One execution platform can link both
        # Mach-O and ELF, so choose the executable name by target OS.
        if reference.partition("@")[0] == "mold" and target_os == "darwin":
            path = "bin/linkers/darwin/{}/ld64.mold".format(linker_info.name)
        else:
            path = "bin/linkers/{}".format(linker_info.name)

        # Keep a single copy for targets sharing a driver. Symlinks across
        # repositories break when Bazel relocates its repository contents cache.
        if not rctx.path(path).exists:
            rctx.file(path, rctx.read(linker_info.source), executable = True, legacy_utf8 = False)
        return struct(
            file = path,
            path = path,
            supports_start_end_lib = "start_end_lib" in linker_info.features,
        )

    linker_path = rctx.path(selection)
    if not linker_path.exists:
        fail("configured linker does not exist: {}".format(selection))
    test = rctx.which("test")
    if not test or rctx.execute([test, "-x", linker_path], quiet = True).return_code:
        fail("configured linker is not executable: {}".format(linker_path))
    return struct(
        file = "",
        path = str(linker_path),
        # A local linker is deliberately treated conservatively. A managed
        # linker backend can advertise stronger capabilities.
        supports_start_end_lib = False,
    )

def _cc_toolchain_str(
        rctx,
        suffix,
        target_os,
        target_arch,
        toolchain_info,
        use_absolute_paths_llvm):
    exec_os = toolchain_info.os
    exec_arch = toolchain_info.arch

    target_pair = _os_arch_pair(target_os, target_arch)

    sysroot_path = toolchain_info.sysroot_paths_dict.get(target_pair)
    sysroot_label = toolchain_info.sysroot_labels_dict.get(target_pair)
    if sysroot_label:
        sysroot_label_str = repr(str(sysroot_label))
    else:
        sysroot_label_str = ""

    libc_overlay = toolchain_info.libc_overlay.get(target_pair)
    _extra_compiler_label = (
        toolchain_info.extra_compiler_files_dict.get(target_pair) or
        toolchain_info.extra_compiler_files_dict.get("") or
        (str(toolchain_info.extra_compiler_files) if toolchain_info.extra_compiler_files else None)
    )
    _extra_linker_label = (
        toolchain_info.extra_linker_files_dict.get(target_pair) or
        toolchain_info.extra_linker_files_dict.get("") or
        (str(toolchain_info.extra_linker_files) if toolchain_info.extra_linker_files else None)
    )

    if not sysroot_path:
        if exec_os == target_os and exec_arch == target_arch:
            # For darwin -> darwin, we can use the macOS SDK path.
            sysroot_path = _default_sysroot_path(rctx, exec_os)
        elif (target_os, target_arch) in _supported_no_sysroot_targets:
            sysroot_path = ""
        else:
            # We are trying to cross-compile without a sysroot, let's bail.
            # TODO: Are there other situations where we can continue?
            return ""

    # Normalize the sysroot to a canonical directory path ending in "/", the
    # same convention used by the `*_path_prefix` arguments. cc_toolchain_config
    # concatenates relative subpaths (no leading slash) and asserts the
    # convention, rather than silently producing malformed flags.
    if sysroot_path:
        sysroot_path = _canonical_dir_path(sysroot_path)

    linker_selection = _dict_value(toolchain_info.linker_dict, target_pair, "")
    linker = _linker_descriptor(
        rctx,
        linker_selection,
        _dict_value(toolchain_info.linker_versions_dict, target_pair, "") if linker_selection else "",
        toolchain_info.linker_paths,
        exec_os,
        target_os,
    )
    if linker == None:
        return ""

    link_flags = _dict_value(toolchain_info.link_flags_dict, target_pair)
    if target_os == "darwin" and linker_selection == "auto" and toolchain_info.distribution_metadata.get("darwin_runtime"):
        # Hermetic Clang has no configured ld64 version. Advertise the minimum
        # that makes Clang pass both the deployment target and the SDK from
        # -isysroot to Apple ld via -platform_version. User flags take precedence.
        link_flags = ["-mlinker-version=520"] + (link_flags or [])

    extra_files_str = repr(":internal-use-tools" if bazel_features.rules.merkle_cache_v2 else ":internal-use-tools-legacy")

    # C++ built-in include directories.
    # This contains both the includes shipped with the compiler as well as the sysroot (or host)
    # include directories. While Bazel's default undeclared inclusions check does not seem to be
    # triggered by header files under the execroot, we still include those paths here as they are
    # visible via the "built_in_include_directories" attribute of CcToolchainInfo as well as to keep
    # them in sync with the directories included in the system module map generated for the stricter
    # "layering_check" feature.
    llvm_version = toolchain_info.llvm_version
    major_llvm_version = int(llvm_version.split(".")[0])
    target_system_name = {
        "darwin-x86_64": "x86_64-apple-macosx",
        "darwin-aarch64": "aarch64-apple-macosx",
        "linux-aarch64": "aarch64-unknown-linux-gnu",
        "linux-armv7": "armv7-unknown-linux-gnueabihf",
        "linux-x86_64": "x86_64-unknown-linux-gnu",
        "linux-riscv64": "riscv64-unknown-linux-gnu",
        "none-riscv32": "riscv32-unknown-none-elf",
        "none-riscv64": "riscv64-unknown-none-elf",
        "none-x86_64": "x86_64-unknown-none",
        "wasm32": "wasm32-unknown-unknown",
        "wasm64": "wasm64-unknown-unknown",
        "wasip1-wasm32": "wasm32-wasip1",
        "wasip1-wasm64": "wasm64-wasip1",
    }[target_pair]

    # Set the value from the configured options if they are present.
    target_system_name = _dict_value(toolchain_info.target_system_name_dict, target_pair, target_system_name)

    target_toolchain_root = _target_root(toolchain_info, target_pair)
    target_toolchain_path_prefix = toolchain_info.toolchain_path_prefix
    if target_pair in toolchain_info.target_toolchain_path_prefixes_dict:
        target_toolchain_path_prefix = toolchain_info.target_toolchain_path_prefixes_dict[target_pair]
    elif "" in toolchain_info.target_toolchain_roots_dict:
        target_toolchain_path_prefix = toolchain_info.target_toolchain_path_prefixes_dict[""]

    target_toolchain_include_path_prefix = target_toolchain_path_prefix
    if not use_absolute_paths_llvm:
        target_toolchain_include_path_prefix = "%workspace%/" + target_toolchain_include_path_prefix

    # C++ built-in include directories:
    resource_dir_version = llvm_version if major_llvm_version < 16 else major_llvm_version
    compiler_rt_version = _runtime_metadata(toolchain_info, target_pair).get("compiler_rt_version", "")
    resource_root = target_toolchain_include_path_prefix
    if compiler_rt_version:
        resource_root = toolchain_info.toolchain_path_prefix
        if not use_absolute_paths_llvm:
            resource_root = "%workspace%/" + resource_root
    cxx_builtin_include_directories = [
        paths.join(target_toolchain_include_path_prefix, "include/c++/v1"),
        paths.join(resource_root, "lib/clang", str(resource_dir_version), "include"),
        # Sanitizer ignorelists (e.g. msan_ignorelist.txt) that Clang auto-loads
        # from the resource directory when a sanitizer is enabled; declared here
        # so Bazel's include validation accepts them as builtin toolchain files.
        paths.join(resource_root, "lib/clang", str(resource_dir_version), "share"),
        # Note(zbarsky): We could avoid this path if we renamed `include/{target_system_name}/c++/v1/__config_site` to `include/c++/v1/__config_site` in the LLVM repo.
        # However, that would preclude sharing it across multiple toolchain definitions.
        paths.join(target_toolchain_include_path_prefix, "include", target_system_name, "c++/v1"),
        # MSan-instrumented libc++ headers (present only when the distribution
        # was configured with `libcxx_url`). msan builds compile against these
        # via -cxx-isystem (see msan_cpp_system_includes in
        # cc_toolchain_config.bzl), so they must be declared builtin includes
        # for both Bazel's include validation and the generated system module
        # map. Without this, `layering_check` fails for libraries (e.g. abseil)
        # that include standard headers under msan. Non-existent when no msan
        # overlay is configured; the module map generator filters absent dirs.
        paths.join(target_toolchain_include_path_prefix, "libcxx-msan/include/c++/v1"),
        paths.join(target_toolchain_include_path_prefix, "libcxx-msan/include", target_system_name, "c++/v1"),
    ]

    if compiler_rt_version:
        cxx_builtin_include_directories.append(paths.join(target_toolchain_include_path_prefix, "include/sanitizer"))

    # TODO(zbarsky): Not sure if these lib64 paths are actually needed for system toolchains?
    if use_absolute_paths_llvm:
        cxx_builtin_include_directories.extend([
            paths.join(target_toolchain_include_path_prefix, "lib64/clang", str(llvm_version), "include"),
            paths.join(target_toolchain_include_path_prefix, "lib64/clang", str(major_llvm_version), "include"),
        ])

    stdlib = _dict_value(toolchain_info.stdlib_dict, target_pair, "builtin-libc++")
    add_cxx_builtin_include_dirs_before_sysroot = target_os == "linux" and stdlib in ["stdc++", "dynamic-stdc++"]
    sysroot_prefix = ""
    if sysroot_path:
        sysroot_prefix = "%sysroot%"
    if target_os == "linux":
        if add_cxx_builtin_include_dirs_before_sysroot:
            cxx_builtin_include_directories.extend(_dict_value(toolchain_info.additional_include_dirs_dict, target_pair, []))

            # Add GCC C++ headers from sysroot when using libstdc++.
            # These paths are needed because clang doesn't automatically add them
            # to the include search path when cross-compiling with a sysroot.
            # See https://github.com/bazel-contrib/toolchains_llvm/issues/533
            if sysroot_path:
                # Common GCC C++ header locations in modern distros (Debian/Ubuntu)
                # Pattern: /usr/include/c++/<version> and /usr/include/<triple>/c++/<version>
                gcc_cxx_include_dirs = _detect_gcc_cxx_headers(rctx, sysroot_path, target_system_name)
                for dir in gcc_cxx_include_dirs:
                    cxx_builtin_include_directories.append(_join(sysroot_prefix, dir))

        cxx_builtin_include_directories.extend([
            _join(sysroot_prefix, "/include"),
            _join(sysroot_prefix, "/usr/include"),
            _join(sysroot_prefix, "/usr/local/include"),
        ])
    elif target_os == "darwin":
        cxx_builtin_include_directories.extend([
            # Clang reads SDKSettings.json from the SDK root when -isysroot is
            # set. Declare the root so Bazel accepts that compiler input.
            sysroot_prefix + "/",
            _join(sysroot_prefix, "/usr/include"),
            _join(sysroot_prefix, "/System/Library/Frameworks"),
        ])
    elif target_os == "none" or target_os == "wasip1":
        if sysroot_prefix:
            cxx_builtin_include_directories.extend([
                _join(sysroot_prefix, "/include"),
            ])
    else:
        fail("Unreachable")

    if not add_cxx_builtin_include_dirs_before_sysroot:
        cxx_builtin_include_directories.extend(_dict_value(toolchain_info.additional_include_dirs_dict, target_pair, []))

    template = """
# CC toolchain for cc-clang-{suffix}.

cc_toolchain_config(
    name = "local-{suffix}",
    exec_arch = "{exec_arch}",
    exec_os = "{exec_os}",
    target_arch = "{target_arch}",
    target_os = "{target_os}",
    target_system_name = {target_system_name},
    toolchain_path_prefix = "{llvm_dist_path_prefix}",
    target_toolchain_path_prefix = "{target_toolchain_path_prefix}",
    tools_path_prefix = "{tools_path_prefix}",
    wrapper_bin_prefix = "{wrapper_bin_prefix}",
    compiler_configuration = {{
      "compiler_rt_version": "{compiler_rt_version}",
      "runtime_profile": "{runtime_profile}",
      "sysroot_path": "{sysroot_path}",
      "stdlib": "{stdlib}",
      "libc_overlay": {libc_overlay},
      "multiarch": "{multiarch_override}",
      "cxx_include_layout": "{cxx_include_layout}",
      "libstdcxx_include_dirs": {libstdcxx_include_dirs},
      "gcc_lib_dirs": {gcc_lib_dirs},
      "gcc_crt_dirs": {gcc_crt_dirs},
      "c_standard": "{c_standard}",
      "cxx_standard": "{cxx_standard}",
      "compile_flags": {compile_flags},
      "conly_flags": {conly_flags},
      "cxx_flags": {cxx_flags},
      "link_flags": {link_flags},
      "archive_flags": {archive_flags},
      "link_libs": {link_libs},
      "fastbuild_compile_flags": {fastbuild_compile_flags},
      "opt_compile_flags": {opt_compile_flags},
      "opt_link_flags": {opt_link_flags},
      "dbg_compile_flags": {dbg_compile_flags},
      "coverage_compile_flags": {coverage_compile_flags},
      "coverage_link_flags": {coverage_link_flags},
      "unfiltered_compile_flags": {unfiltered_compile_flags},
      "extra_compile_flags": {extra_compile_flags},
      "extra_cxx_flags": {extra_cxx_flags},
      "extra_link_flags": {extra_link_flags},
      "extra_archive_flags": {extra_archive_flags},
      "extra_link_libs": {extra_link_libs},
      "extra_opt_compile_flags": {extra_opt_compile_flags},
      "extra_opt_link_flags": {extra_opt_link_flags},
      "extra_dbg_compile_flags": {extra_dbg_compile_flags},
      "extra_coverage_compile_flags": {extra_coverage_compile_flags},
      "extra_coverage_link_flags": {extra_coverage_link_flags},
      "extra_unfiltered_compile_flags": {extra_unfiltered_compile_flags},
    }},
    extra_known_features = {extra_known_features},
    extra_enabled_features = {extra_enabled_features},
    cxx_builtin_include_directories = {cxx_builtin_include_directories},
    llvm_version = "{llvm_version}",
    linker_path = {linker_path},
    linker_supports_start_end_lib = {linker_supports_start_end_lib},
    test_mold = {test_mold},
    fat_lto_mold = {fat_lto_mold},
    fat_lto_llvmgold = {fat_lto_llvmgold},
)

{toolchain_registration}
"""

    template = template + """
filegroup(
    name = "sysroot-components-{suffix}",
    srcs = [{sysroot_label_str}],
)
"""

    if use_absolute_paths_llvm:
        template = template + """
filegroup(
    name = "cxx_builtin_include_files-{suffix}",
    srcs = [],
)

filegroup(
    name = "compiler-components-{suffix}",
    srcs = [
        ":sysroot-components-{suffix}",
        {extra_compiler_files}
    ],
)

filegroup(
    name = "linker-components-{suffix}",
    srcs = [
        ":local-{suffix}_optional_linker_files",
        ":sysroot-components-{suffix}",
        {linker_file}
        {extra_linker_files}
        {libc_overlay_input}
    ],
)

filegroup(name = "archiver-files-{suffix}", srcs = [{extra_files_str}])
filegroup(name = "assembler-files-{suffix}", srcs = [{extra_files_str}])
filegroup(name = "compiler-files-{suffix}", srcs = [":compiler-components-{suffix}", {extra_files_str}])
filegroup(name = "dwp-files-{suffix}", srcs = [{extra_files_str}])
filegroup(name = "linker-files-{suffix}", srcs = [":linker-components-{suffix}", {extra_files_str}])
filegroup(name = "objcopy-files-{suffix}", srcs = [{extra_files_str}])
filegroup(name = "strip-files-{suffix}", srcs = [{extra_files_str}])
"""
    else:
        template = template + """
filegroup(
    name = "cxx_builtin_include_files-{suffix}",
    srcs = [
        "{target_toolchain_root}:{cxx_builtin_include_label}",
        {compiler_resource_headers}
        {extra_compiler_files}
    ],
)

filegroup(
    name = "compiler-components-{suffix}",
    srcs = [
        ":cxx_builtin_include_files-{suffix}",
        ":sysroot-components-{suffix}",
        "{target_toolchain_root}:extra_config_site",
        "{toolchain_root}:clang",
        {extra_compiler_files}
    ],
)

filegroup(
    name = "linker-components-{suffix}",
    srcs = [
        ":local-{suffix}_optional_linker_files",
        ":sysroot-components-{suffix}",
        "{toolchain_root}:clang",
        "{toolchain_root}:ld",
        "{toolchain_root}:ar",
        "{target_toolchain_root}:{lib_label}",
        {linker_file}
        {extra_linker_files}
        {libc_overlay_input}
    ],
)

filegroup(name = "archiver-files-{suffix}", srcs = ["{llvm_dist_label_prefix}{ar_label}", {extra_files_str}])
filegroup(name = "assembler-files-{suffix}", srcs = ["{llvm_dist_label_prefix}as", {extra_files_str}])
filegroup(name = "compiler-files-{suffix}", srcs = [":compiler-components-{suffix}", {extra_files_str}])
filegroup(name = "dwp-files-{suffix}", srcs = ["{llvm_dist_label_prefix}dwp", {extra_files_str}])
filegroup(name = "linker-files-{suffix}", srcs = [":linker-components-{suffix}", {extra_files_str}])
filegroup(name = "objcopy-files-{suffix}", srcs = ["{llvm_dist_label_prefix}objcopy", {extra_files_str}])
filegroup(name = "strip-files-{suffix}", srcs = ["{llvm_dist_label_prefix}strip", {extra_files_str}])
"""

    template = template + """
# Bazel assumes all_files is a superset of the other file groups.
filegroup(
    name = "all-files-{suffix}",
    srcs = [
        ":archiver-files-{suffix}",
        ":assembler-files-{suffix}",
        ":compiler-files-{suffix}",
        ":dwp-files-{suffix}",
        ":linker-files-{suffix}",
        ":objcopy-files-{suffix}",
        ":strip-files-{suffix}",
        ":internal-use-tool-binaries",
    ],
)

system_module_map(
    name = "module-{suffix}",
    cxx_builtin_include_files = ":cxx_builtin_include_files-{suffix}",
    cxx_builtin_include_directories = {cxx_builtin_include_directories},
    extra_cxx_builtin_include_files = {extra_cxx_builtin_include_files},
    sysroot_files = ":sysroot-components-{suffix}",
    sysroot_path = "{sysroot_path}",
)

filegroup(name = "runtime-libs-empty-{suffix}", srcs = [])
{sanitizer_runtime_filegroup}
cc_toolchain(
    name = "cc-clang-{suffix}",
    all_files = "all-files-{suffix}",
    ar_files = "archiver-files-{suffix}",
    as_files = "assembler-files-{suffix}",
    compiler_files = "compiler-files-{suffix}",
    dwp_files = "dwp-files-{suffix}",
    linker_files = "linker-files-{suffix}",
    objcopy_files = "objcopy-files-{suffix}",
    strip_files = "strip-files-{suffix}",
    toolchain_config = "local-{suffix}",
    module_map = "module-{suffix}",
    supports_header_parsing = True,{runtime_lib_attrs}
)
"""

    # Filter out non-existing directories with absolute paths as they
    # result in a -Wincomplete-umbrella warning when mentioned in the
    # system module map. Note that this filtering is skipped for remote
    # execution because it is not possible to check directory existence.
    filtered_cxx_builtin_include_directories = cxx_builtin_include_directories if _is_remote(rctx, exec_os, exec_arch) else [
        dir
        for dir in cxx_builtin_include_directories
        if _is_hermetic_or_exists(rctx, dir, sysroot_path)
    ]

    # On macOS the sanitizer runtimes are dynamic-only and referenced as
    # `@rpath/libclang_rt.<san>_osx_dynamic.dylib`, so the dylib must travel
    # with sanitized binaries. Expose the matching runtime through
    # `dynamic_runtime_lib`: Bazel links it via the solib directory (with an
    # `@loader_path` rpath) and ships it in the binary's runfiles. Bazel only
    # consults these attributes when the `static_link_cpp_runtimes` feature is
    # enabled, which cc_toolchain_config.bzl arranges whenever a sanitizer
    # feature is on. Scoped to the hermetic toolchain; the host toolchain's
    # runtime is found at its absolute location. The computed text is passed as
    # a format argument (not inlined in the template) so its select() braces
    # are not re-interpreted by the outer format().
    runtime_lib_attrs = ""
    runtime_lib_filegroup = ""
    if target_os == "darwin" and not use_absolute_paths_llvm:
        runtime_lib_attrs = """
    static_runtime_lib = ":runtime-libs-empty-{suffix}",
    dynamic_runtime_lib = ":sanitizer-runtime-libs-{suffix}",""".format(suffix = suffix)

        # Like runtime_lib_attrs, this is passed as a format argument rather
        # than inlined into the template, so its select() braces are not
        # re-interpreted by the outer format().
        #
        # Sanitizers combine, so the enabled ones cannot be picked with a single
        # select() over the use_* settings: they all match at once and Bazel
        # rejects the ambiguous match. dynamic_runtime_lib takes one label, so
        # instead of selecting the label, select the filegroup's contents -- one
        # single-condition select() per sanitizer, concatenated. A combined
        # build then gets exactly the runtimes it enabled, and no combination is
        # ambiguous.
        runtime_lib_filegroup = """
filegroup(
    name = "sanitizer-runtime-libs-{suffix}",
    srcs = select({{
        "{use_asan}": ["{root}:libclang_rt-asan-darwin"],
        "//conditions:default": [],
    }}) + select({{
        "{use_lsan}": ["{root}:libclang_rt-lsan-darwin"],
        "//conditions:default": [],
    }}) + select({{
        "{use_ubsan}": ["{root}:libclang_rt-ubsan-darwin"],
        "//conditions:default": [],
    }}) + select({{
        "{use_tsan}": ["{root}:libclang_rt-tsan-darwin"],
        "//conditions:default": [],
    }}),
)
""".format(
            suffix = suffix,
            root = target_toolchain_root,
            use_asan = str(Label("//toolchain/config:use_asan")),
            use_lsan = str(Label("//toolchain/config:use_lsan")),
            use_ubsan = str(Label("//toolchain/config:use_ubsan")),
            use_tsan = str(Label("//toolchain/config:use_tsan")),
        )

    runtime_metadata = _runtime_metadata(toolchain_info, target_pair)
    if _has_distribution_requirements(toolchain_info, target_pair):
        template += """
distribution_requirements(
    name = "distribution-requirements-{suffix}",
    distribution = {distribution_name},
    requirements = {distribution_requirements},
    runtime_distribution = {runtime_distribution},
    runtime_requirements = {runtime_requirements},
    target = "{target_os}-{target_arch}",
    target_system_name = {target_system_name},
    stdlib = {distribution_stdlib},
    selection = {distribution_selection},
    variant = {distribution_variant},
    target_constraints = {distribution_target_constraints},
)
config_setting(
    name = "distribution-compatible-{suffix}",
    flag_values = {{":distribution-requirements-{suffix}": "compatible"}},
)
"""
    condition = str(rctx.attr.feature_condition) if rctx.attr.feature_condition else ""
    return template.format(
        distribution_selection = repr(condition.rsplit(":", 1)[0] + ":selection") if condition else "None",
        distribution_variant = repr(condition.rsplit(":", 1)[-1].removeprefix("variant_")),
        distribution_target_constraints = repr(_toolchain_registration(rctx, suffix, target_os, target_arch, toolchain_info)["target_compatible_with"]),
        distribution_name = repr(toolchain_info.distribution_metadata.get("distribution", toolchain_info.distribution_metadata.get("archive", toolchain_info.toolchain_root))),
        distribution_requirements = repr(json.encode(toolchain_info.distribution_metadata.get("requirements", {}))),
        runtime_distribution = repr(runtime_metadata.get("distribution", runtime_metadata.get("archive", target_toolchain_root))),
        runtime_requirements = repr(json.encode(runtime_metadata.get("runtime_requirements", {}))),
        distribution_stdlib = repr(select_target_stdlib(stdlib, exec_os, exec_arch, target_os, target_arch, toolchain_info.toolchain_path_prefix, target_toolchain_path_prefix)),
        toolchain_registration = _registration_str(_toolchain_registration(rctx, suffix, target_os, target_arch, toolchain_info)),
        suffix = suffix,
        target_os = target_os,
        target_arch = target_arch,
        exec_os = exec_os,
        exec_arch = exec_arch,
        target_system_name = repr(target_system_name),
        extra_cxx_builtin_include_files = repr(target_toolchain_root + ":extra_config_site") if not use_absolute_paths_llvm else "None",
        llvm_dist_label_prefix = toolchain_info.llvm_dist_label_prefix,
        llvm_dist_path_prefix = toolchain_info.llvm_dist_path_prefix,
        toolchain_root = toolchain_info.toolchain_root,
        target_toolchain_root = target_toolchain_root,
        target_toolchain_path_prefix = target_toolchain_path_prefix,
        compiler_rt_version = compiler_rt_version,
        runtime_profile = runtime_metadata.get("runtime_profile", ""),
        compiler_resource_headers = repr(toolchain_info.toolchain_root + (":resource_headers" if bazel_features.rules.merkle_cache_v2 else ":resource_headers_legacy")) + "," if compiler_rt_version else "",
        tools_path_prefix = toolchain_info.tools_path_prefix,
        wrapper_bin_prefix = toolchain_info.wrapper_bin_prefix,
        sysroot_label_str = sysroot_label_str,
        sysroot_path = sysroot_path,
        stdlib = stdlib,
        libc_overlay = repr(libc_overlay),
        libc_overlay_input = repr(libc_overlay) + "," if libc_overlay else "",
        multiarch_override = toolchain_info.multiarch_dict.get(target_pair, ""),
        cxx_include_layout = toolchain_info.cxx_include_layout_dict.get(target_pair, ""),
        libstdcxx_include_dirs = _list_to_string(_dict_value(toolchain_info.libstdcxx_include_dirs_dict, target_pair)),
        gcc_lib_dirs = _list_to_string(_dict_value(toolchain_info.gcc_lib_dirs_dict, target_pair)),
        gcc_crt_dirs = _list_to_string(_dict_value(toolchain_info.gcc_crt_dirs_dict, target_pair)),
        c_standard = _dict_value(toolchain_info.c_standard_dict, target_pair, ""),
        cxx_standard = _dict_value(toolchain_info.cxx_standard_dict, target_pair, "c++17"),
        compile_flags = _list_to_string(_dict_value(toolchain_info.compile_flags_dict, target_pair)),
        conly_flags = _list_to_string(_dict_value(toolchain_info.conly_flags_dict, target_pair, [])),
        cxx_flags = _list_to_string(_dict_value(toolchain_info.cxx_flags_dict, target_pair)),
        link_flags = _list_to_string(link_flags),
        archive_flags = _list_to_string(_dict_value(toolchain_info.archive_flags_dict, target_pair)),
        link_libs = _list_to_string(_dict_value(toolchain_info.link_libs_dict, target_pair)),
        fastbuild_compile_flags = _list_to_string(_dict_value(toolchain_info.fastbuild_compile_flags_dict, target_pair)),
        opt_compile_flags = _list_to_string(_dict_value(toolchain_info.opt_compile_flags_dict, target_pair)),
        opt_link_flags = _list_to_string(_dict_value(toolchain_info.opt_link_flags_dict, target_pair)),
        dbg_compile_flags = _list_to_string(_dict_value(toolchain_info.dbg_compile_flags_dict, target_pair)),
        coverage_compile_flags = _list_to_string(_dict_value(toolchain_info.coverage_compile_flags_dict, target_pair)),
        coverage_link_flags = _list_to_string(_dict_value(toolchain_info.coverage_link_flags_dict, target_pair)),
        unfiltered_compile_flags = _list_to_string(_dict_value(toolchain_info.unfiltered_compile_flags_dict, target_pair)),
        extra_compile_flags = _list_to_string(_dict_value(toolchain_info.extra_compile_flags_dict, target_pair)),
        extra_cxx_flags = _list_to_string(_dict_value(toolchain_info.extra_cxx_flags_dict, target_pair)),
        extra_link_flags = _list_to_string(_dict_value(toolchain_info.extra_link_flags_dict, target_pair)),
        extra_archive_flags = _list_to_string(_dict_value(toolchain_info.extra_archive_flags_dict, target_pair)),
        extra_link_libs = _list_to_string(_dict_value(toolchain_info.extra_link_libs_dict, target_pair)),
        extra_opt_compile_flags = _list_to_string(_dict_value(toolchain_info.extra_opt_compile_flags_dict, target_pair)),
        extra_opt_link_flags = _list_to_string(_dict_value(toolchain_info.extra_opt_link_flags_dict, target_pair)),
        extra_dbg_compile_flags = _list_to_string(_dict_value(toolchain_info.extra_dbg_compile_flags_dict, target_pair)),
        extra_coverage_compile_flags = _list_to_string(_dict_value(toolchain_info.extra_coverage_compile_flags_dict, target_pair)),
        extra_coverage_link_flags = _list_to_string(_dict_value(toolchain_info.extra_coverage_link_flags_dict, target_pair)),
        extra_unfiltered_compile_flags = _list_to_string(_dict_value(toolchain_info.extra_unfiltered_compile_flags_dict, target_pair)),
        extra_known_features = _list_to_string(toolchain_info.extra_known_features),
        extra_enabled_features = _list_to_string(toolchain_info.extra_enabled_features),
        extra_files_str = extra_files_str,
        cxx_builtin_include_directories = _list_to_string(filtered_cxx_builtin_include_directories),
        cxx_builtin_include_label = "cxx_builtin_include" if bazel_features.rules.merkle_cache_v2 else "include",
        lib_label = "lib" if bazel_features.rules.merkle_cache_v2 else "lib_legacy",
        # Mach-O archives use libtool syntax, including when cross-compiling on Linux.
        ar_label = "bin/llvm-libtool-darwin" if target_os == "darwin" else "ar",
        extra_compiler_files = ("\"%s\"," % _extra_compiler_label) if _extra_compiler_label else "",
        llvm_version = llvm_version,
        linker_path = repr(linker.path),
        test_mold = repr("@@{}_test_mold//:linker".format(rctx.attr.name)),
        fat_lto_mold = repr("@@{}_fat_lto_mold//:linker".format(rctx.attr.name)) if rctx.attr.fat_lto_llvmgold else "None",
        fat_lto_llvmgold = repr(str(rctx.attr.fat_lto_llvmgold)) if rctx.attr.fat_lto_llvmgold else "None",
        linker_supports_start_end_lib = linker.supports_start_end_lib,
        # With Merkle-tree directory inputs, internal-use-tools already owns
        # the complete bin directory. Listing a file below it separately
        # creates a sandbox input-path collision. Older Bazel versions use the
        # explicit legacy file list and still need the selected linker here.
        linker_file = repr(linker.file) + "," if linker.file and not bazel_features.rules.merkle_cache_v2 else "",
        extra_linker_files = ("\"%s\"," % _extra_linker_label) if _extra_linker_label else "",
        runtime_lib_attrs = runtime_lib_attrs,
        sanitizer_runtime_filegroup = runtime_lib_filegroup,
    )

def _is_remote(rctx, exec_os, exec_arch):
    return not (_os_from_rctx(rctx) == exec_os and _arch_from_rctx(rctx) == exec_arch)

def _convenience_targets_str(rctx, use_absolute_paths, llvm_dist_rel_path, llvm_dist_label_prefix, exec_dl_ext, llvm_bin):
    """Generate `cc_import`/`native_binary` aliases for the exec-platform LLVM distribution.

    These aliases (`clang`, `llvm-cov`, host `libc++`, ...) reference only the
    exec-platform LLVM distribution -- i.e. the binaries you `bazel run` and the
    libraries you might link host tools against. They are intentionally not
    parameterised over the target platform: when cross-compiling, the matching
    target-platform libraries live under the corresponding entry in
    `target_toolchain_roots` and should be referenced from there directly.
    """
    tools = _aliased_tools + [name for name in _optional_aliased_tools if llvm_bin == None or llvm_bin.get_child(name).exists]
    if use_absolute_paths:
        llvm_dist_label_prefix = ":"
        for libname in _aliased_libs:
            filename = "lib/{}.{}".format(libname, exec_dl_ext)
            rctx.symlink(paths.join(llvm_dist_rel_path, filename), filename)

    lib_target_strs = []
    for name in _aliased_libs:
        template = """
cc_import(
    name = "{name}",
    shared_library = "{{llvm_dist_label_prefix}}lib/lib{name}.{{exec_dl_ext}}",
)""".format(name = name)
        lib_target_strs.append(template)

    tool_target_strs = []
    for name in tools:
        src = "bin/" + name
        if use_absolute_paths:
            # internal-use-tools can stage the whole bin/ directory for every
            # compile and link. Keep optional tools out of those inputs.
            if name in _optional_aliased_tools:
                src = "optional-tools/" + name
            rctx.symlink(llvm_bin.get_child(name), src)

        # Without `llvm_bin`, it is unknown whether the LLVM has an optional
        # tool, so keep wildcard builds from requiring it.
        tags = ["manual"] if llvm_bin == None and name in _optional_aliased_tools else []
        template = """
native_binary(
    name = "{name}",
    out = "{name}",
    src = "{{llvm_dist_label_prefix}}{src}",
    tags = {tags},
)""".format(name = name, src = src, tags = tags)
        tool_target_strs.append(template)

    return "\n".join(lib_target_strs + tool_target_strs).format(
        llvm_dist_label_prefix = llvm_dist_label_prefix,
        exec_dl_ext = exec_dl_ext,
    )

def _is_hermetic_or_exists(rctx, path, sysroot_path):
    path = path.replace("%sysroot%", sysroot_path).replace("//", "/")
    if not path.startswith("/"):
        return True
    return rctx.path(path).exists
