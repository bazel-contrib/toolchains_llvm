# Distribution catalogue profiles

`extra_llvm_distribution_files` accepts JSON/JSONC catalogues. Existing checksum
entries remain `"archive-name": "sha256"`; optional `_meta` fields describe all
entries in that file. Rebuilt packages can also use a release-qualified URL as
the key and a descriptor containing `sha256` and `package_revision` as its value.
Existing catalogues require no changes.

```jsonc
{
  "_meta": {
    "base_url": { "": "https://example.org/releases/{version}/" },
    "platforms": {
      "linux-x86_64": "my-llvm-{version}-linux-x86_64.tar.zst",
    },
    "strip_prefix": "",
    "runtime_requirements": {
      "features": ["-asan", "-msan"],
      "stdlib": { "linux-x86_64": ["stdc++", "dynamic-stdc++"] },
    },
  },
  "my-llvm-23.1.2-linux-x86_64.tar.zst": "<sha256>",
}
```

| Header field                       | Meaning                                                                                                                                                                                                                                     |
| ---------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `base_url`                         | Existing default (`""`) or per-version URL templates; `{version}` is expanded before appending the filename.                                                                                                                                |
| `platforms`                        | Execution OS/architecture keys mapped to exact archive filename templates using `{version}`. No wildcard/prefix matching. Every entry must match at least one template. Explicit mappings take precedence over conventional-name discovery. |
| `version`                          | Optional explicit LLVM version for archives whose names do not contain it. Otherwise the first numeric hyphen-separated segment supplies the version, including a following LLVM-style `rcN` segment.                                       |
| `package_name`                     | Optional nonempty package-family name. Revision numbers are compared only within the same explicitly named family and compiler version/platform.                                                                                            |
| `package_revision`                 | Optional nonnegative integer packaging revision; requires `package_name`. A per-entry descriptor can override the header's revision. This is not an LLVM prerelease/version suffix.                                                         |
| `strip_prefix`                     | Directory to strip during extraction; `""` means the archive already has `bin/` and `lib/` at its root. Omission preserves conventional prefix inference.                                                                                   |
| `target_runtimes`                  | Target OS/architecture keys mapped to exact archive filename templates using `{version}`. References checksum entries in the enabled catalogue data, with matching LLVM versions and platform metadata.                                     |
| `requirements`                     | Compiler/profile constraints, checked regardless of which target runtime root is selected.                                                                                                                                                  |
| `runtime_requirements`             | Constraints on the headers/libraries in this archive, checked only when it is the selected target runtime root. Accepts the same fields as `requirements`.                                                                                  |
| `requirements.features`            | Signed configuration-level feature names, as in feature overrides: `"msan"` requires it, `"-asan"` excludes it. All must match. Explicitly disabled features take precedence.                                                               |
| `requirements.stdlib`              | Target OS/architecture keys (or `""` fallback) mapped to allowed standard libraries. A missing target entry is unrestricted. `stdc++`/`dynamic-stdc++` also admit their version-suffixed forms.                                             |
| `requirements.targets`             | Optional list of supported target OS/architecture keys. Other targets fail during toolchain resolution.                                                                                                                                     |
| `requirements.target_environments` | Linux target OS/architecture keys mapped to nonempty lists of exact LLVM ABI environments, such as `gnu`, `gnueabihf` or `musl`. The environment comes from the configured target triple, not its vendor or optional `-elf` suffix.         |

Use separate files when package families have different requirements or layouts.
Later files replace earlier checksums; a checksum-only override retains the
earlier URL and metadata. A later nonempty profile replaces the earlier profile.
Inline checksum overrides also retain a matching file's metadata. Custom names
need explicit `platforms` mappings for automatic `first`/`latest` selection.

## Package identities and revisions

A filename is not a unique package identity. For example, hermetic-LLVM's
`llvm-23.1.6-1` and `llvm-23.1.6-2` releases both contain an archive named
`llvm-toolchain-minimal-23.1.6-linux-amd64-musl.tar.zst`, but with different bytes
and checksums. The release directory must not be discarded or the old hash
replaced when a new revision appears.

Use full release-qualified URLs to retain both identities:

```jsonc
{
  "_meta": {
    "package_name": "hermetic-llvm",
    "platforms": {
      "linux-x86_64": "llvm-toolchain-minimal-{version}-linux-amd64-musl.tar.zst",
    },
    "strip_prefix": "",
  },
  "https://github.com/hermeticbuild/hermetic-llvm/releases/download/llvm-23.1.6-1/llvm-toolchain-minimal-23.1.6-linux-amd64-musl.tar.zst": {
    "sha256": "<revision-1-sha256>",
    "package_revision": 1,
  },
  "https://github.com/hermeticbuild/hermetic-llvm/releases/download/llvm-23.1.6-2/llvm-toolchain-minimal-23.1.6-linux-amd64-musl.tar.zst": {
    "sha256": "<revision-2-sha256>",
    "package_revision": 2,
  },
}
```

The compiler version remains `23.1.6`. Automatic exact-version and
`first`/`latest` compiler selection prefer the highest numeric package revision
within that family and execution platform; revision 10 sorts after revision 9.
Unrelated families or equally ranked alternatives remain ambiguous rather than
silently overwriting one another. URL/path keys remain distinct throughout
selection, URL lookup, checksum lookup and recorded distribution metadata.
For these entries, `platforms` matches the actual archive filename, while a
`base_url` template is ignored because the key already supplies the URL.

Pin an older package with the existing `distribution` attribute, using its
complete URL together with its compiler version:

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.6",
    distribution = "https://github.com/hermeticbuild/hermetic-llvm/releases/download/llvm-23.1.6-1/llvm-toolchain-minimal-23.1.6-linux-amd64-musl.tar.zst",
    extra_llvm_distribution_files = ["@toolchains_llvm//toolchain/distributions:hermetic_llvm.jsonc"],
    use_builtin_llvm_distributions = False,
    stdlib = {"linux-x86_64": "stdc++"},
)
```

That pin names a Linux x86_64 executable archive and is not portable to a
different execution platform. A bare filename no longer identifies a particular
hermetic-LLVM rebuild; use the full URL. The original filename-to-checksum format
continues to work for unambiguous conventional distributions.

Metadata is recorded alongside the extracted compiler and follows shared-archive
feature overrides. Requirements are checked against the selected variant's
configuration during toolchain resolution, independently for target and execution
configurations (`--features` and `--host_features`). Inactive variants and
nonmatching target platforms are not rejected. Rule-local `features` do not
select a distribution. Manually supplied toolchain roots without the generated
metadata file retain their existing behavior.

Compiler and target-runtime capabilities are independent. `requirements` always
comes from the selected execution compiler. `runtime_requirements` comes from
the selected target root, whether that is the compiler archive, an automatically
selected catalogue companion, or an explicit `target_toolchain_roots` entry.
A supplied target root therefore replaces bundled-runtime restrictions, not
compiler restrictions. Standard-library checks use the effective library after
the normal cross-build fallback, sharing the selection logic with custom target
triples. Repeating the execution root is not a separate target runtime.

For example, a compiler-only archive can exclude bundled libc++ and sanitizers
through `runtime_requirements` without forbidding a separately supplied,
compatible target runtime. Roots without metadata are caller-managed: absence
of restrictions does not prove runtime completeness, LLVM-version compatibility,
ABI compatibility or instrumentation. Supply matching compiler-rt, libc++, ABI
and unwind libraries as needed; the catalogue does not build missing runtimes.

Profiles describe one runtime family per target OS/CPU. Use separate catalogue
profiles or explicit target roots for GNU and musl runtime families. An OS/CPU
match alone is not an ABI match, and `target_environments` is an exact ABI check,
not a minimum glibc/musl version guarantee.

## MSan-specific distributions

The opt-in `@toolchains_llvm//toolchain/distributions:msan.jsonc` catalogue
provides matched LLVM 22.1.8 compiler and MSan-instrumented libc++ packages from
[RealtimeRoboticsGroup/toolchains](https://github.com/RealtimeRoboticsGroup/toolchains/releases/tag/22.1.8).
It supports Linux x86_64 and AArch64, including cross-compilation between them.
The catalogue also provides a macOS AArch64 compiler for cross-building these
Linux targets. This does not enable native macOS MemorySanitizer.
The executable compiler follows the execution platform. Headers, compiler-rt
(including sanitizer runtimes and builtins), libc++ and its instrumented overlay
follow the target platform. All archives are checksum-pinned to the compiler's
exact LLVM version. There are no separate runtime version selectors or
caller-provided runtime URLs/checksums to keep in sync.

Cross-compilation still requires a target sysroot containing the C library and
startup objects, configured through the normal `llvm.sysroot` tag / `sysroot`
attribute. The compiler/runtime catalogue does not supply an operating-system
sysroot. Existing sysroot, multiarch, flag and linker configuration remains
available; an explicit `target_toolchain_roots` entry takes precedence over the
catalogued target runtime.

Select this catalogue through an `llvm.feature_override` with
`features = ["msan"]`, as shown in the README. The profile requires MSan and
rejects incompatible sanitizer combinations. Its supplied runtime requires
`builtin-libc++` and the `gnu` target environment; a musl triple is rejected
during toolchain selection, including cross-builds. These GNU archives do not
provide a musl MSan implementation. Keep an ordinary
compiler as the default for non-MSan targets and execution tools. The catalogue
is curated separately from the official LLVM updater.

For another complete archive intended only for MemorySanitizer builds, declare:

```jsonc
"requirements": { "features": ["msan"] }
```

The requirement validates usage; it does not enable instrumentation. Companion
archives can be declared in the same header:

```jsonc
"overlays": {
  "libcxx-msan": {
    "22.1.8": {
      "linux-x86_64": {
        "url": "https://example.org/{version}/libcxx-msan-{version}.tar.zst",
        "sha256": "<64 hexadecimal characters>",
        "strip_prefix": "", // optional; the archive root is used by default
      },
    },
  },
}
```

The structure is output directory → exact LLVM version → archive platform →
archive descriptor. Output names must be simple directory names, not paths.
URLs may contain `{version}`; every overlay requires a SHA-256. A missing version
or platform is an error, not a fallback to another runtime. The main compiler's
overlay uses the execution platform; a target runtime's overlay uses its target
platform. Specifying `libcxx_url` together with a catalogued
`libcxx-msan` overlay is rejected rather than combining two runtime sources.

Declare target runtime archives in the header, referring to ordinary checksum
entries in the enabled distribution data:

```jsonc
"target_runtimes": {
  "linux-x86_64": "clang+llvm-{version}-x86_64-linux-gnu-ubuntu-22.04.tar.zst",
  "linux-aarch64": "clang+llvm-{version}-aarch64-linux-gnu.tar.zst",
}
```

Each referenced archive must declare the matching `platforms` key and the exact
same LLVM version as the selected compiler. Its own layout, URL, overlays and
`runtime_requirements` are used. The archive supplies target headers/libraries;
its executables are
never used as cross-build tools. The native target reuses the compiler archive.
Other runtime archives are materialized only for configured cross targets with
a sysroot, not merely because they are listed in the catalogue. Compiler-only
catalogues without `target_runtimes` retain the existing sysroot/libstdc++ path.

An optional `libcxx_url` overlay is different: the base compiler remains usable
without MSan, and the existing `msan` feature selects the instrumented libc++.
Do not mark that ordinary base compiler MSan-only merely because an overlay
was configured. Match the compiler and instrumented runtime LLVM versions.

## hermetic-llvm packages

The opt-in `@toolchains_llvm//toolchain/distributions:hermetic_llvm.jsonc`
catalogue provides LLVM 23.1.2 (`llvm-23.1.2-2`) and 23.1.6 (`llvm-23.1.6-1`)
Linux/macOS packages for x86_64 and AArch64. Exact pins retain their release's
checksums; `latest:major==23` selects 23.1.6. It is not merged into the default
catalogue and is currently curated separately from the official LLVM updater.

The packages contain a multicall LLVM executable and Clang resource headers,
not libc++, compiler-rt, sanitizer runtimes, or an Apple LTO plugin. Linux support
uses the host/sysroot's libstdc++ and libgcc; macOS uses Apple SDK libc++ and
`linker = "auto"`. When using the compiler archive as the target root, the
runtime profile explicitly excludes sanitizers and bundled Linux libc++.
An explicitly supplied target root replaces those runtime restrictions; its
headers, libraries, LLVM version and ABI must match the requested configuration.
This does not add runtime downloads to the compiler-only catalogue. LTO/plugin
availability is not added or guaranteed by accepting the compiler archive.

Other compiler-only packages may omit auxiliary tools or top-level `include/`.
Required compiler/linker tools and Clang resource headers remain required.
Missing optional tools are not added to ordinary action inputs; features such as
coverage or `.dwp` generation still need the corresponding tools installed.
