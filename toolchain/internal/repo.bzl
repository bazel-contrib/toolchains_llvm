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
load(
    "//toolchain/internal:common.bzl",
    _attr_dict = "attr_dict",
    _platform_is_supported = "platform_is_supported",
    _supported_os_arch_keys = "supported_os_arch_keys",
)
load(
    "//toolchain/internal:llvm_distributions.bzl",
    _download_llvm = "download_llvm",
    _required_llvm_version_rctx = "required_llvm_version_rctx",
    _select_llvm = "select_llvm",
)

_target_pairs = ", ".join(_supported_os_arch_keys())

# Atributes common to both `llvm` and `toolchain` repository rules.
common_attrs = {
    "urls": attr.string_list_dict(
        mandatory = False,
        doc = ("URLs to LLVM pre-built binary distribution archives, keyed by host OS " +
               "release name and architecture, e.g. darwin-x86_64, darwin-aarch64, " +
               "ubuntu-20.04-x86_64, etc., or a less specific OS and arch pair " +
               "({}). ".format(_target_pairs) +
               "May also need the `strip_prefix` attribute. " +
               "Consider also setting the `sha256` attribute. An empty key is " +
               "used to specify a fallback default for all hosts. This attribute " +
               "overrides `distribution`, `llvm_version`, `llvm_mirror` and " +
               "`alternative_llvm_sources` attributes if the host OS key is present."),
    ),
    "sha256": attr.string_dict(
        mandatory = False,
        doc = "The expected SHA-256 of the file downloaded as per the `urls` attribute.",
    ),
    "distribution": attr.string(
        default = "auto",
        doc = ("Exact catalogue identity (filename or full release-qualified URL) " +
               "for the configured LLVM version. Rebuilt packages with identical " +
               "filenames require the full URL, including their package revision. " +
               "'auto' selects by execution platform and LLVM version, preferring " +
               "the highest fourth-component package version in the same release/filename family."),
    ),
    "llvm_version_allow_prereleases": attr.bool(
        default = False,
        doc = ("Allow prereleases in first/latest LLVM selection only. " +
               "Requirements still apply. Exact version pins are unaffected."),
    ),
    "llvm_versions": attr.string_dict(
        mandatory = False,
        doc = ("LLVM version strings, keyed by host OS release name and architecture, " +
               "e.g. darwin-x86_64, darwin-aarch64, ubuntu-20.04-x86_64, etc., or a " +
               "less specific OS and arch pair ({}). ".format(_target_pairs) +
               "An empty key is used to specify a fallback default for all hosts. " +
               "If no `toolchain_roots` is given, then the toolchain will be looked up " +
               "in the list of known llvm_distributions using the provided version. " +
               "If unset, a default value is set from the `llvm_version` attribute."),
    ),
    "extra_llvm_distributions": attr.string_dict(
        mandatory = False,
        doc = ("Map additional distribution names or URLs to their SHA-256 values. " +
               "Use utils/extra_distributions.sh -v <version> for official LLVM releases."),
    ),
    "extra_llvm_distribution_files": attr.label_list(
        allow_files = [".json", ".jsonc"],
        doc = ("Additional distribution JSON/JSONC files to merge in order after " +
               "the bundled table and before extra_llvm_distributions. Labels may " +
               "refer to files in the root module or another repository."),
    ),
    "use_builtin_llvm_distributions": attr.bool(
        default = True,
        doc = ("Whether bundled LLVM distributions participate in version and " +
               "host-platform selection. Disable this to use only entries from " +
               "extra_llvm_distribution_files and extra_llvm_distributions."),
    ),
    "exec_os": attr.string(
        mandatory = False,
        doc = "Execution platform OS, if different from host OS.",
    ),
    "exec_arch": attr.string(
        mandatory = False,
        doc = "Execution platform architecture, if different from host arch.",
    ),
    "supported_platforms": attr.string_list(
        mandatory = False,
        doc = ("Platforms this toolchain is configured on, e.g., linux, " +
               "darwin-aarch64. On any other platform the repository is empty " +
               "and the host's locally configured C++ toolchain is used " +
               "instead. If empty, the toolchain is configured on every " +
               "platform, and an unsupported OS is an error."),
    ),
}

llvm_repo_attrs = dict(common_attrs)
llvm_repo_attrs.update({
    "darwin_runtime_catalog": attr.label(allow_single_file = True, doc = "Internal Darwin compiler-rt and libLTO catalogue."),
    "llvm_version": attr.string(
        doc = ("One of the supported versions of LLVM, e.g. 12.0.0; used with the " +
               "`auto` value for the `distribution` attribute, and as a default value " +
               "for the `llvm_versions` attribute. This value can be set to `first` or " +
               "`latest` in order to find the respective first or latest LLVM version " +
               "supported on the OS/arch. Further, requirements can be provided, e.g. " +
               "`latest:major==23`, `latest:major==23,minor==1`, or `latest:~=23.1.0,!=23.1.2`. " +
               "An exact fourth numeric component pins the package revision, e.g. " +
               "23.1.6.2 selects package revision 2 while configuring LLVM 23.1.6. " +
               "Selectors use the pinned catalogue and configured extras, not live release discovery."),
    ),
    "strip_prefix": attr.string_dict(
        mandatory = False,
        doc = "The prefix to strip from the extracted file from the `urls` attribute.",
    ),
    "llvm_mirror": attr.string(
        doc = "Base URL for an LLVM release mirror." +
              "\n\n" +
              "Archives are addressed as <mirror>/<package_version>/<basename>. " +
              "The package version includes a fourth numeric component for rebuilt packages, " +
              "so different packaging revisions do not share a mirror path." +
              "\n\n" +
              "If provided, this mirror will be given precedence over the official LLVM release " +
              "sources (see: " +
              "https://github.com/bazel-contrib/toolchains_llvm/toolchain/internal/llvm_distributions.bzl).",
    ),
    "alternative_llvm_sources": attr.string_list(
        doc = "Patterns for alternative LLVM release sources. Unlike URLs specified for `llvm_mirror` " +
              "these do not have to follow the same structure as the official LLVM release sources." +
              "\n\n" +
              "Patterns may include `{package_version}` (including the packaging revision), " +
              "`{distribution}` (the canonical identity), `{llvm_version}` (the compiler " +
              "version, i.e. 13.0.0) and `{basename}` (which will be replaced with the filename " +
              "used by the official LLVM release sources for a particular distribution; i.e. " +
              "`llvm-13.0.0-x86_64-linux-gnu-ubuntu-20.04.tar.xz`)." +
              "\n\n" +
              "As with `llvm_mirror`, these sources will take precedence over the official LLVM " +
              "release sources.",
    ),
    "libclang_rt": attr.label_keyed_string_dict(
        mandatory = False,
        doc = ("Additional libclang_rt libraries to overlay into the downloaded LLVM " +
               "distribution. The key is the label of a libclang_rt library, " +
               "and the value is `\"{llvm_target_name}/{library_name}.a\"`."),
    ),
    "libcxx_url": attr.string(
        mandatory = False,
        doc = ("URL of an archive containing a memory-sanitizer-instrumented build of " +
               "libc++ (headers under `include/` and libraries under `lib/`). When set, " +
               "it is extracted into `libcxx-msan/` in the distribution and used in place " +
               "of the regular libc++ for builds with MemorySanitizer enabled " +
               "(`--features=msan`, Linux only)."),
    ),
    "libcxx_sha256": attr.string(
        mandatory = False,
        doc = "The expected SHA-256 of the archive downloaded as per the `libcxx_url` attribute.",
    ),
    "netrc": attr.string(
        mandatory = False,
        doc = "Path to the netrc file for authenticated LLVM URL downloads.",
    ),
    "auth_patterns": attr.string_dict(
        mandatory = False,
        doc = "An optional dict mapping host names to custom authorization patterns.",
    ),
})

_compiler_configuration_attrs = {
    "cache_libcxx_modules": attr.bool(
        doc = "Allow disk and remote caching of the standalone runtime's std and std.compat module actions. Consumer actions remain cacheable either way.",
    ),
    "runtime_variant": attr.string(doc = "Linux ABI in a release runtime_catalog, for example glibc-2.28 (default), glibc-2.39 or musl-1.2.6."),
    "catalogue_profile": attr.string(doc = "Internal runtime profile selected by sanitizer features."),
    "runtime_catalog": attr.label(
        allow_single_file = [".json", ".jsonc"],
        doc = "Optional release or standalone runtime catalogue. On an llvm.toolchain tag, sanitizer profiles register feature-selected runtime variants. Explicit target toolchain roots take precedence.",
    ),
    "catalogue_musl_sysroot": attr.label(doc = "Internal native musl C sysroot for an automatic runtime."),
    "catalogue_glibc_roots": attr.label_keyed_string_dict(
        doc = "Internal: lazy GNU/Linux sysroots for versioned runtime catalogues.",
    ),
    "catalogue_runtime_exports": attr.label_keyed_string_dict(
        doc = "Internal: lazily downloaded archives for export_runtime.",
    ),
    "catalogue_runtime_roots": attr.label_keyed_string_dict(
        doc = "Internal: target runtime repositories declared by llvm_toolchain.",
    ),
    "sysroot": attr.string_dict(
        mandatory = False,
        doc = ("System path or fileset, for each target OS and arch pair you want to support " +
               "({}), ".format(_target_pairs) +
               "used to indicate the set of files that form the sysroot for the compiler. " +
               "If the value begins with exactly one forward slash '/', then the value is " +
               "assumed to be a system path. Else, the value will be assumed to be a label " +
               "containing the files and the sysroot path will be taken as the path to the " +
               "package of this label."),
    ),
    "multiarch": attr.string_dict(
        mandatory = False,
        doc = ("Multiarch triple used to construct sysroot include and library paths " +
               "(e.g. `<sysroot>/usr/include/<multiarch>` or, for Yocto-style sysroots, " +
               "`<sysroot>/usr/include/c++/<ver>/<multiarch>`), for each target OS and arch pair " +
               "({}). ".format(_target_pairs) +
               "If unset, a default is chosen per target. Useful when the sysroot uses a " +
               "non-standard multiarch tuple, e.g. Yocto `aarch64-oe4t-linux`."),
    ),
    "cxx_include_layout": attr.string_dict(
        mandatory = False,
        doc = ("How libstdc++ headers and gcc runtime libraries are laid out in the " +
               "sysroot. Allowed values per target OS/arch pair " +
               "({}): ".format(_target_pairs) +
               "`debian` (default): `/usr/include/<multiarch>/c++/<ver>` and " +
               "`/usr/lib/gcc/<multiarch>/<ver>`; `yocto`: " +
               "`/usr/include/c++/<ver>/<multiarch>` and `/usr/lib/<multiarch>/<ver>`. " +
               "`libstdcxx_include_dirs`, `gcc_lib_dirs` and `gcc_crt_dirs` override " +
               "parts of it."),
    ),
    "libstdcxx_include_dirs": attr.string_list_dict(
        mandatory = False,
        doc = ("libstdc++ header directories, relative to the sysroot, for each target " +
               "OS and arch pair ({}), replacing those of ".format(_target_pairs) +
               "`cxx_include_layout`. `{version}` is the libstdc++ version, " +
               "`{multiarch}` the multiarch tuple and `{triple}` the builtin tuple " +
               "(e.g. `aarch64-linux-gnu`), which `multiarch` does not change."),
    ),
    "gcc_lib_dirs": attr.string_list_dict(
        mandatory = False,
        doc = ("gcc runtime library directories (`-L`), relative to the sysroot, " +
               "replacing those of `cxx_include_layout`. Takes the same templates " +
               "as `libstdcxx_include_dirs`."),
    ),
    "gcc_crt_dirs": attr.string_list_dict(
        mandatory = False,
        doc = ("Directories, relative to the sysroot, that also hold crtbegin.o and " +
               "friends (`-B` and `-L`), replacing those of `cxx_include_layout`. " +
               "Takes the same templates as `libstdcxx_include_dirs`."),
    ),
    "cxx_builtin_include_directories": attr.string_list_dict(
        mandatory = False,
        doc = ("Additional builtin include directories to be added to the default system " +
               "directories, for each target OS and arch pair you want to support " +
               "({}); ".format(_target_pairs) +
               "an empty key supplies a default for target pairs without an explicit entry. " +
               "See documentation for bazel's create_cc_toolchain_config_info."),
    ),
    "libc_overlay": attr.string_dict(
        doc = "LLVM libc overlay archive labels by Linux target, supplied by llvm.libc_overlay.",
    ),
    "stdlib": attr.string_dict(
        mandatory = False,
        doc = ("stdlib implementation, for each target OS and arch pair you want to support " +
               "({}), ".format(_target_pairs) +
               "linked to the compiled binaries. An empty key can be used to specify a " +
               "value for all target pairs. Possible values are `builtin-libc++` (default) " +
               "which uses the libc++ shipped with clang, `libc++` which uses libc++ available on " +
               "the host or sysroot, `stdc++` which uses (static) libstdc++ available on the host " +
               "or sysroot, `dynamic-stdc++` (optionally `dynamic-stdc++-<ver>`) which is like " +
               "`stdc++` but links `libstdc++.so` instead of `libstdc++.a`, and `none` which uses " +
               "`-nostdlib` with the compiler."),
    ),
    "target_system_name": attr.string_dict(
        mandatory = False,
        doc = ("Target triple, for each target OS and arch pair you want to support ({}). ".format(_target_pairs) +
               "Passed to the compiler as `--target` and used to find the target's libc++. " +
               "The triple names an architecture, so set it per pair. If unset, the pair's " +
               "default triple is used, for example `x86_64-unknown-linux-gnu`. " +
               "Linux overrides must use arch-vendor-linux-environment[-elf] with a " +
               "recognized GNU or musl ABI environment. This does not download a sysroot " +
               "or build runtimes. A musl environment also sets `target_libc` to `musl`; " +
               "supply a compatible musl sysroot and `target_toolchain_roots`. " +
               "Neither the triple nor the libc metadata specifies a minimum libc version."),
    ),
    "cxx_standard": attr.string_dict(
        mandatory = False,
        doc = ("C++ standard, for each target OS and arch pair you want to support " +
               "({}), ".format(_target_pairs) +
               "passed as `-std` flag to the compiler. An empty key can be used to specify a " +
               "value for all target pairs. Default value is c++17."),
    ),
    "c_standard": attr.string_dict(
        mandatory = False,
        doc = ("C standard, for each target OS and arch pair you want to support " +
               "({}), ".format(_target_pairs) +
               "passed as `-std` flag to the compiler for C (not C++) files. An empty key can be " +
               "used to specify a value for all target pairs. If unset, no `-std` flag is passed " +
               "and the compiler's default C standard is used."),
    ),
    # For default values of all the below flags overrides, consult
    # toolchain/cc_toolchain_config.bzl.
    "compile_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Append to the default compile_flags before extra_compile_flags. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair ({}). An empty key applies to all.".format(_target_pairs)),
    ),
    "conly_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra flags for compiling C (not C++) files, " +
               "for each target OS and arch pair you want to support " +
               "({}); an empty key adds to all.".format(", ".join(_supported_os_arch_keys()))),
    ),
    "cxx_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Append to the default cxx_flags before extra_cxx_flags. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair ({}). An empty key applies to all.".format(_target_pairs)),
    ),
    "link_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Append to the default link_flags before extra_link_flags. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair ({}). An empty key applies to all.".format(_target_pairs)),
    ),
    "archive_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Override for archive_flags, replacing the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to override " +
               "({}); empty key overrides all.".format(_target_pairs)),
    ),
    "link_libs": attr.string_list_dict(
        mandatory = False,
        doc = ("Override for link_libs, replacing the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to override " +
               "({}); empty key overrides all.".format(_target_pairs)),
    ),
    "fastbuild_compile_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Override for fastbuild_compile_flags, replacing the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to override " +
               "({}); empty key overrides all.".format(_target_pairs)),
    ),
    "opt_compile_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Override for opt_compile_flags, replacing the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to override " +
               "({}); empty key overrides all.".format(_target_pairs)),
    ),
    "opt_link_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Override for opt_link_flags, replacing the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to override " +
               "({}); empty key overrides all.".format(_target_pairs)),
    ),
    "dbg_compile_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Override for dbg_compile_flags, replacing the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to override " +
               "({}); empty key overrides all.".format(_target_pairs)),
    ),
    "coverage_compile_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Override for coverage_compile_flags, replacing the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to override " +
               "({}); empty key overrides all.".format(_target_pairs)),
    ),
    "coverage_link_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Override for coverage_link_flags, replacing the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to override " +
               "({}); empty key overrides all.".format(_target_pairs)),
    ),
    "unfiltered_compile_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Override for unfiltered_compile_flags, replacing the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to override " +
               "({}); empty key overrides all.".format(_target_pairs)),
    ),
    # Same as the above flags, but instead of overriding the defaults, it just adds extras
    "extra_compile_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra compile_flags, added after default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to add " +
               "({}); an empty key adds all.".format(_target_pairs)),
    ),
    "extra_cxx_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra cxx_flags, added after default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to add " +
               "({}); an empty key adds all.".format(_target_pairs)),
    ),
    "extra_link_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra link_flags, added after the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to add " +
               "({}); an empty key adds all.".format(_target_pairs)),
    ),
    "extra_archive_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra archive_flags, added after the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to add " +
               "({}); an empty key adds all.".format(_target_pairs)),
    ),
    "extra_link_libs": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra for link_libs, added after the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to add " +
               "({}); an empty key adds all.".format(_target_pairs)),
    ),
    "extra_opt_compile_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra opt_compile_flags, added after the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to add " +
               "({}); an empty key adds all.".format(_target_pairs)),
    ),
    "extra_opt_link_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra opt_link_flags, added after the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to add " +
               "({}); an empty key adds all.".format(_target_pairs)),
    ),
    "extra_dbg_compile_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra dbg_compile_flags, added after the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to add " +
               "({}); an empty key adds all.".format(_target_pairs)),
    ),
    "extra_coverage_compile_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra coverage_compile_flags, added after the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to add " +
               "({}); an empty key adds all.".format(_target_pairs)),
    ),
    "extra_coverage_link_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra coverage_link_flags, added after the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to add " +
               "({}); an empty key adds all.".format(_target_pairs)),
    ),
    "extra_unfiltered_compile_flags": attr.string_list_dict(
        mandatory = False,
        doc = ("Extra unfiltered_compile_flags, added after the default values. " +
               "`{toolchain_path_prefix}` in the flags will be substituted by the path " +
               "to the root LLVM distribution directory. Provide one list for each " +
               "target OS and arch pair you want to add " +
               "({}); an empty key adds all.".format(_target_pairs)),
    ),
    "target_settings": attr.string_list_dict(
        mandatory = False,
        doc = ("Override the toolchain's `target_settings` attribute."),
    ),
    "extra_compiler_files": attr.label(
        mandatory = False,
        doc = ("Files to be made available in the sandbox for compile actions. " +
               "Mostly useful for providing files containing lists of flags, e.g. " +
               "sanitizer ignorelists."),
    ),
    "extra_linker_files": attr.label(
        mandatory = False,
        doc = ("Files to be made available in the sandbox for link actions. " +
               "Useful for providing files such as linker scripts."),
    ),
    "extra_compiler_files_dict": attr.string_dict(
        mandatory = False,
        doc = ("Per-target files to be made available in the sandbox for compile actions. " +
               "Keys are target OS-arch pairs (e.g. 'linux-x86_64') or empty string for all targets. " +
               "Values are label strings. Intended for use via the bzlmod `llvm.extra_compiler_files` tag."),
    ),
    "extra_linker_files_dict": attr.string_dict(
        mandatory = False,
        doc = ("Per-target files to be made available in the sandbox for link actions. " +
               "Keys are target OS-arch pairs (e.g. 'linux-x86_64') or empty string for all targets. " +
               "Values are label strings. Intended for use via the bzlmod `llvm.extra_linker_files` tag."),
    ),
    "extra_enabled_features": attr.label_list(
        mandatory = False,
        doc = ("Extra `cc_feature` features to add to this toolchain in an initially " +
               "enabled state. This attribute has limited integration with `cc_feature`, " +
               "and does not run additional correctness checks or handle things like `data` " +
               "files. This is only offered as a migration bridge for projects transitioning " +
               "to rule-based toolchain configurations, or sharing of simple argument sets " +
               "with older toolchains."),
    ),
    "extra_known_features": attr.label_list(
        mandatory = False,
        doc = ("Extra `cc_feature` features to add to this toolchain in an initially " +
               "disabled state. This attribute has limited integration with `cc_feature`, " +
               "and does not run additional correctness checks or handle things like `data` " +
               "files. This is only offered as a migration bridge for projects transitioning " +
               "to rule-based toolchain configurations, or sharing of simple argument sets " +
               "with older toolchains."),
    ),
}

llvm_config_attrs = dict(common_attrs)
llvm_config_attrs.update(_compiler_configuration_attrs)
llvm_config_attrs.update({
    "feature_condition": attr.label(doc = "Internal configuration predicate for a feature-conditioned toolchain variant."),
    "feature_variants": attr.label_list(doc = "Internal registration manifests for feature-conditioned toolchain variants."),
    "feature_base_llvm": attr.label(doc = "Internal shared LLVM archive for a feature variant."),
    "distribution_metadata": attr.label(doc = "Internal metadata of the downloaded LLVM archive, available without downloading it."),
    "test_mold_version": attr.string(
        doc = "Catalogue version or selector for test_link_mold. Defaults to mold 3.1.0.",
    ),
    "fat_lto_mold_version": attr.string(
        doc = "Catalogue version or selector for release links with fat_lto_llvmgold. Defaults to mold 3.1.0.",
    ),
    "fat_lto_llvmgold": attr.label(
        allow_single_file = True,
        doc = "Optional matching LLVMgold.so for fat_lto_link. Selects mold for marked Linux links. Include runtime libraries in the plugin target's runfiles.",
    ),
    "linker": attr.string_dict(
        mandatory = False,
        doc = ("Linker selection for each target OS and architecture pair ({}). " +
               "Use an empty value (the default) for the linker included in the " +
               "selected LLVM distribution, `auto` for the execution platform's " +
               "native linker, a linker name from the bundled catalogue, or an " +
               "absolute path to a linker executable. Bare `mold` may derive its " +
               "version from an injected mold module. An empty key applies to all " +
               "targets.").format(_target_pairs),
    ),
    "linker_version_allow_prereleases": attr.bool(
        default = False,
        doc = ("Allow prereleases in first/latest catalogued linker selection, including mold. " +
               "Requirements still apply. Exact pins and LLVM selection are unaffected."),
    ),
    "linker_version": attr.string(
        doc = ("Default version or version requirement for catalogued linkers, " +
               "for example `2.42.1` or `latest:>=2.40.0,<3`. If unset, mold " +
               "may derive its version from an injected mold module."),
    ),
    "linker_versions": attr.string_dict(
        mandatory = False,
        doc = ("Linker versions or version requirements keyed by target OS and " +
               "architecture pair ({}). An empty key applies to all targets and " +
               "is initialized from linker_version when this attribute is unset.").format(_target_pairs),
    ),
    "extra_linker_distribution_files": attr.label_list(
        allow_files = [".json", ".jsonc"],
        doc = ("Additional linker catalogue JSON/JSONC files. Files are merged " +
               "in order after the built-in catalogue, and later entries override " +
               "earlier entries for the same linker, version, and execution platform."),
    ),
    "use_builtin_linker_distributions": attr.bool(
        default = True,
        doc = ("Whether the built-in linker catalogue participates in linker " +
               "version and execution-platform selection. Disable this to use " +
               "only extra_linker_distribution_files."),
    ),
    "linker_repository": attr.label(
        allow_single_file = True,
        doc = "Internal manifest for versioned linker executables. Set automatically by llvm_toolchain.",
    ),
    "toolchain_roots": attr.string_dict(
        mandatory = False,
        # TODO: Ideally, we should be taking a filegroup label here instead of a package path, but
        # we ultimately need to subset the files to be more selective in what we include in the
        # sandbox for which operations, and it is not straightforward to subset a filegroup.
        doc = ("System or package path, keyed by host OS release name and architecture, e.g. " +
               "darwin-x86_64, darwin-aarch64, ubuntu-20.04-x86_64, etc., or a less specific " +
               "OS and arch pair ({}), to be used as the LLVM toolchain ".format(_target_pairs) +
               "distributions. An empty key can be used to specify a fallback default for " +
               "all hosts, e.g. with the llvm_toolchain_repo rule. " +
               "If the value begins with exactly one forward slash '/', then the value is " +
               "assumed to be a system path and the toolchain is configured to use absolute " +
               "paths. Else, the value will be assumed to be a bazel package containing the " +
               "filegroup targets as in BUILD.llvm_repo."),
    ),
    "target_toolchain_roots": attr.string_dict(
        mandatory = False,
        # TODO: Ideally, we should be taking a filegroup label here instead of a package path, but
        # we ultimately need to subset the files to be more selective in what we include in the
        # sandbox for which operations, and it is not straightforward to subset a filegroup.
        doc = ("System or package path, keyed by target OS release name and architecture, e.g. " +
               "darwin-x86_64, darwin-aarch64, ubuntu-20.04-x86_64, etc., or a less specific " +
               "OS and arch pair ({}), to be used as the LLVM toolchain ".format(_target_pairs) +
               "distributions. If the value begins with exactly one forward slash '/', then " +
               "the value is assumed to be a system path and the toolchain is configured to use " +
               "absolute paths. Else, the value will be assumed to be a bazel package " +
               "containing the filegroup targets as in BUILD.llvm_repo."),
    ),
    "absolute_paths": attr.bool(
        default = False,
        doc = "Use absolute paths in the toolchain. Avoids sandbox overhead.",
    ),
    "extra_exec_compatible_with": attr.string_list_dict(
        mandatory = False,
        doc = "Extra constraints to be added to exec_compatible_with for each target",
    ),
    "extra_target_compatible_with": attr.string_list_dict(
        mandatory = False,
        doc = "Extra constraints to be added to target_compatible_with for each target",
    ),
    "_cc_toolchain_config_bzl": attr.label(
        default = "//toolchain:cc_toolchain_config.bzl",
    ),
    "_build_toolchain_tpl": attr.label(
        default = "//toolchain:BUILD.toolchain.tpl",
    ),
    "_darwin_cc_wrapper_sh_tpl": attr.label(
        default = "//toolchain:osx_cc_wrapper.sh.tpl",
    ),
    "_cc_wrapper_sh_tpl": attr.label(
        default = "//toolchain:cc_wrapper.sh.tpl",
    ),
    "_cpp_module_deps_scanner_sh_tpl": attr.label(
        default = "//toolchain:cpp_module_deps_scanner.sh.tpl",
    ),
})

def llvm_repo_impl(rctx):
    if not _platform_is_supported(rctx):
        rctx.file("BUILD.bazel", executable = False)
        return None

    llvm_version = _required_llvm_version_rctx(rctx)
    major_llvm_version = int(llvm_version.split(".")[0])

    rctx.file(
        "BUILD.bazel",
        content = rctx.read(Label("//toolchain:BUILD.llvm_repo.tpl")).format(
            # The versioning changed.
            LLVM_VERSION = major_llvm_version if major_llvm_version >= 16 else llvm_version,
        ),
        executable = False,
    )

    updated_attrs = _download_llvm(rctx)

    # We try to avoid patches to the downloaded repo so that it is easier for
    # users to bring their own LLVM distribution through `http_archive`. If we
    # do want to make changes, then we should do it through a patch file, and
    # document it for users of toolchain_roots attribute.

    if hasattr(rctx, "repo_metadata"):
        if updated_attrs == _attr_dict(rctx.attr):
            return rctx.repo_metadata(reproducible = True)
        else:
            return rctx.repo_metadata(attrs_for_reproducibility = updated_attrs)
    else:
        return updated_attrs

def llvm_metadata_repo_impl(rctx):
    """Describe the archive that `llvm_repo_impl` downloads, without downloading it.

    The toolchain repository is fetched whenever its toolchains are registered,
    even if a build never selects them, so it must not depend on the archive.
    """
    metadata = _select_llvm(rctx).metadata if _platform_is_supported(rctx) else {}
    rctx.file("BUILD.bazel", "exports_files([\"distribution_metadata.json\"])\n", executable = False)
    rctx.file("distribution_metadata.json", json.encode(metadata), executable = False)
