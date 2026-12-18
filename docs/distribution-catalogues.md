# Distribution catalogue profiles

`extra_llvm_distribution_files` accepts JSON/JSONC catalogues. Checksum entries
remain `"archive-name-or-URL": "sha256"`; optional `_meta` fields describe all
entries in that file. Existing catalogs require no changes.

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
| `version`                          | Optional explicit LLVM/package version for archives whose names do not contain it. A fourth numeric component pins the package revision; compiler configuration uses the first three components, preserving LLVM RC suffixes.               |
| `strip_prefix`                     | Directory to strip during extraction; `""` means the archive already has `bin/` and `lib/` at its root. Omission preserves conventional prefix inference.                                                                                   |
| `target_runtimes`                  | Target OS/architecture keys mapped to exact archive filename templates using `{version}`. References checksum entries in the enabled catalogue data, with matching LLVM versions and platform metadata.                                     |
| `requirements`                     | Compiler/profile constraints, checked regardless of which target runtime root is selected.                                                                                                                                                  |
| `runtime_requirements`             | Constraints on the headers/libraries in this archive, checked only when it is the selected target runtime root. Accepts the same fields as `requirements`.                                                                                  |
| `requirements.features`            | Signed configuration-level feature names, as in feature overrides: `"msan"` requires it, `"-asan"` excludes it. All must match. Explicitly disabled features take precedence.                                                               |
| `requirements.stdlib`              | Target OS/architecture keys (or `""` fallback) mapped to allowed standard libraries. A missing target entry is unrestricted. `stdc++`/`dynamic-stdc++` also admit their version-suffixed forms.                                             |
| `requirements.targets`             | Optional list of supported target OS/architecture keys. Other targets fail during toolchain resolution.                                                                                                                                     |
| `requirements.target_environments` | Linux target OS/architecture keys mapped to nonempty lists of exact LLVM ABI environments, such as `gnu`, `gnueabihf` or `musl`. The environment comes from the configured target triple, not its vendor or optional `-elf` suffix.         |

Use separate files when package families have different requirements or layouts.
`target_runtimes` accepts complete catalog identities as well as filename
templates. A filename can reference a URL-keyed entry only when it identifies
one archive unambiguously. If several release URLs reuse that filename, specify
the complete release-qualified runtime identity; no revision is guessed.

Later files replace earlier checksums; a checksum-only override retains the
earlier URL and metadata. A later nonempty profile replaces the earlier profile.
Inline checksum overrides also retain a matching file's metadata. Custom names
need explicit `platforms` mappings for automatic `first`/`latest` selection.

## Package versions and identities

An optional fourth numeric component identifies a package revision independently
of the LLVM compiler version. For example, hermetic-LLVM's `llvm-23.1.6-2`
release is package version `23.1.6.2`, containing compiler version `23.1.6`.

- `llvm_version = "23.1.6"` selects the highest cataloged package revision for
  that compiler and execution platform.
- `llvm_version = "23.1.6.2"` pins revision 2 across the supported execution
  platforms. Only `23.1.6` is used for compiler configuration and runtime
  compatibility.
- `first`/`latest` and their requirements compare LLVM compiler versions,
  then choose the highest package revision for the selected version.
  Use an exact four-component pin to require a particular revision.
- Numeric revision 10 sorts after 9. Package revisions do not make a stable
  compiler an LLVM prerelease; ordinary LLVM RC handling is unchanged.

The package version comes from the archive name or a matching versioned release
directory. Both dotted `23.1.6.2` and upstream's `23.1.6-2` spelling are
recognized there. The latter is normalized for package selection, not treated
as a SemVer prerelease. Compiler versions and their RC suffixes remain separate.

A filename alone is not a unique package identity. The `llvm-23.1.6-1` and
`llvm-23.1.6-2` releases contain identically named archives with different
bytes. Keep the full release-qualified URL as the checksum key:

```jsonc
{
  "_meta": {
    "platforms": {
      "linux-x86_64": "llvm-toolchain-minimal-{version}-linux-amd64-musl.tar.zst",
    },
    "strip_prefix": "",
  },
  "https://github.com/hermeticbuild/hermetic-llvm/releases/download/llvm-23.1.6-1/llvm-toolchain-minimal-23.1.6-linux-amd64-musl.tar.zst": "<revision-1-sha256>",
  "https://github.com/hermeticbuild/hermetic-llvm/releases/download/llvm-23.1.6-2/llvm-toolchain-minimal-23.1.6-linux-amd64-musl.tar.zst": "<revision-2-sha256>",
}
```

The ordinary filename-to-checksum schema is unchanged: there are no separate
revision fields or archive descriptors. A release-qualified URL is the canonical
identity and final download fallback; `platforms` matches the physical filename using the compiler
version. Both older package identities and their checksums remain available.

Revisions are compared only within the same release/filename family, after
matching the compiler version and execution platform. Different providers or
package-name prefixes and equally ranked alternatives remain ambiguous.
The existing `distribution` setting can still pin a complete archive URL;
unlike a four-component version pin, such a URL pin selects one execution
platform.

Selection uses the catalog pinned by the project's toolchains_llvm dependency
and configured extras, never a live release query. Upgrading the catalog makes
new revisions available; an existing four-component pin remains unchanged.

Each full archive identity has a fixed SHA-256. New revisions get new identities;
they do not replace an old entry's checksum. The updater rejects a changed hash
for an existing hermetic release URL. If upstream replaces an archive in place,
downloads fail checksum verification instead of silently accepting new bytes.

Configured `llvm_mirror` and `alternative_llvm_sources` are tried before the
canonical HTTP(S) URL, always using the same pinned checksum. Mirror paths are
`<llvm_mirror>/<package_version>/<filename>`: rebuilt packages use e.g.
`23.1.6.2`, not the shared compiler-only `23.1.6` directory. Alternative-source
templates may use `{package_version}`, `{llvm_version}` (compiler version),
`{basename}` and `{distribution}` (complete canonical identity). Local path
identities remain direct local inputs.

Explicit `urls`, or a mirror URL supplied through `distribution`, retain a
catalog's requirements and companion runtimes when the supplied SHA-256 uniquely
identifies its archive. Recorded metadata retains the canonical catalog identity;
the mirror remains the download location. Query strings and fragments are
preserved verbatim and do not participate in package-version parsing.

A matching host entry in `urls` overrides `distribution`, `llvm_version`,
`llvm_mirror` and `alternative_llvm_sources`. Both compiler configuration and
download policy follow that selected archive, not the unused fallback settings.
A complete catalog URL in `urls` also supplies its pinned checksum and resolves
otherwise ambiguous checksum matches. Its checksum cannot be changed in place.

For a private URL, a new checksum that matches no catalog entry selects a
caller-managed archive, even if its filename resembles a cataloged package.
It does not inherit that package's policies; `llvm_version` remains the compiler
configuration hint. Add a distinct catalog entry/profile to describe its layout,
requirements or companion runtimes. A mirror with a cataloged filename but no
checksum is rejected rather than assigned unverified catalog policies.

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
catalog provides stable LLVM 23+ Linux/macOS packages for x86_64 and AArch64.
It is not merged into the default catalog. `utils/update_distributions.sh`
discovers upstream package revisions and compiler versions, requires GitHub
SHA-256 asset digests, and retains existing entries. It refuses to replace a
recorded checksum if an existing release URL changes. Unsupported platforms,
resource-only archives, draft releases and prereleases are not added.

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
