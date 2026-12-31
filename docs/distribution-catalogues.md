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
`runtime_requirements` are used. The archive supplies headers and libraries for
the target. The execution compiler supplies the tools. Compiler catalogue
mappings apply only to cross targets with a configured sysroot. Native builds
continue to use the compiler's runtime unless you opt in to a separate
[`runtime_catalog`](#standalone-linux-runtimes). Explicit
`target_toolchain_roots` take precedence, including the empty-key fallback.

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
not libc++, compiler-rt, sanitizer runtimes, or an Apple LTO plugin. By default Linux
uses the host or sysroot's libstdc++ and libgcc. macOS uses Apple SDK libc++ and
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

## Automatic runtime selection

The Bzlmod `llvm.toolchain` tag can choose a distribution family and a
compatible prebuilt runtime for the execution platform's native target.
Selection uses pinned local catalogues. It does not query GitHub during builds.

```starlark
llvm.toolchain(
    name = "tc",
    llvm_version = "getenv(LLVM_VERSION,latest:major==23)",
    llvm_source = "prefer-hermetic",
    glibc_version = "2.39",
)
```

| `llvm_source`     | Selection                                                                      |
| ----------------- | ------------------------------------------------------------------------------ |
| `llvm` (default)  | Keep the usual official LLVM catalogue and any explicitly configured archives. |
| `hermetic`        | Require a hermetic compiler and compatible prebuilt runtime.                   |
| `prefer-hermetic` | Prefer a matching pair. Allow official LLVM when no Linux ABI is required.     |

The optional `llvm_sources` dictionary overrides the scalar per execution
platform. For example, `llvm_sources = {"linux-aarch64": "hermetic", "linux-x86_64": "hermetic"}`
requires hermetic packages on these two platforms. The optional empty key
overrides the scalar fallback. Omitted platforms default to `llvm` when no
scalar or empty key is supplied.

The resolver filters the compiler versions against the requested ABI and
each runtime's `compatible_compilers` before applying `first` or `latest`.
Each entry lists the exact LLVM versions known to work with that runtime.
For example, the Darwin arm64 runtime in the 23.1.8 catalogue lists
`["23.1.5", "23.1.8"]`. Bazel skips 23.1.6 and 23.1.7 even though they fall
between those releases. An omitted version may simply be untested.

If 23.1.8 is the only eligible LLVM 23 compiler, both
`first:major==23` and `latest:major==23` select 23.1.8 even if an older
official release exists. A fourth component pins the package revision.
A failed download or integrity check never triggers a fallback.

On Linux, an explicit `glibc_version` is a deployment requirement. Both
`hermetic` and `prefer-hermetic` fail if the requested compiler and glibc
baseline have no compatible pair. This prevents accidental use of the host
sysroot. Omit `glibc_version` to let `prefer-hermetic` try glibc 2.28 and
then fall back to official LLVM. A musl request on Linux always requires a pair.
Linux deployment settings do not constrain Darwin selection.

Use `extra_runtime_catalogs` to supply additional verified base catalogues.
A matching local pin takes precedence over a bundled pin for the same
compiler version, target and C library. Two matching local pins are ambiguous.

Linux defaults to glibc 2.28. Select 2.39 to target that baseline.
For an independent native musl configuration, replace `glibc_version` with
`musl_version = "1.2.6"`. To offer both from one compiler, add this variant
to the example above.

```starlark
llvm.feature_override(
    name = "tc",
    features = ["portable"],
    targets = ["linux-aarch64", "linux-x86_64"],
    musl_version = "1.2.6",
)
```

`--features=portable` selects the musl target triple, C sysroot and C++
runtime. The compiler must work with both ABIs. Use the base musl profile
without sanitizer features. Add static link flags separately if needed.
Use explicit catalogues and sysroots for cross compilation.

A libc switch must replace the target triple, runtime and C sysroot together.
The automatic `musl_version` override above supplies all three. A manual
switch on a catalogue-backed toolchain must set `target_system_name` and
`sysroot` for that target in the same override as the runtime. Select the
runtime with `runtime_catalog`, `runtime_variant` within a release, or a
`target_toolchain_roots` entry keyed by that exact target. A default root
with an empty key cannot declare a libc switch. If the base has a
target-specific sysroot, replace that entry explicitly or use
`reset = ["sysroot"]` together with a new default. Resetting the mapping
without supplying a replacement is insufficient. An explicit runtime
root also takes precedence over the catalogue. Clear inherited roots with
`reset = ["target_toolchain_roots"]` when switching back to a catalogue.
A linker-only override keeps the existing ABI.

### Darwin AArch64 runtimes

Darwin uses the Apple SDK's libc++ and libSystem. Its combined archive adds
compiler-rt builtins, profiling, libFuzzer, sanitizer headers and dylibs, and the LLVM
plugin for Apple ld. It contains no SDK files. Clang rejects `-fsanitize=memory` for Darwin
targets. Run [MemorySanitizer](https://clang.llvm.org/docs/MemorySanitizer.html#supported-platforms)
in a Linux VM or on a Linux runner.
To build and verify a local archive on Apple Silicon, run

```sh
bazel run @llvm_toolchain//:export_runtime -- --version 23.1.5 \
  --triple aarch64-apple-darwin --compatible-compiler 23.1.8 \
  --output dist/llvm-runtime/darwin-arm64
tests/scripts/run_darwin_runtime_tests.sh dist/llvm-runtime/darwin-arm64/*.json 23.1.8.1
```

The runtime workflow uploads the archive and catalogue for testing. The
generated catalogue uses a local file URL by default. When moving it,
update the URL to the archive's absolute `file://` location. Add the JSON
to a Bazel package and set `extra_runtime_catalogs = ["//:darwin.json"]`
on the toolchain tag. For the Apple linker set
`linker = {"darwin-aarch64": "auto"}`. The curated `23.1.8.json` includes
the Apple Silicon runtime from LLVM 23.1.5, verified with hermetic LLVM
23.1.8.1. No extra catalogue is required for that combination.

## Standalone Linux runtimes

A `runtime_catalog` pairs a downloaded compiler with a separate, SHA-256
pinned target archive. The compiler supplies Clang, LLD, the LLVM tools and
Clang's resource headers. The target archive supplies libc++ headers,
`__config_site`, static libc++, libc++abi and libunwind, compiler-rt builtins,
CRT objects and the profile library for coverage and PGO. Both x86-64 and
AArch64 support glibc and musl with libc++ ABI 1. A versioned glibc
runtime selects a matching native sysroot. Unversioned pins retain the
host default. For musl, provide a matching C sysroot and set
`target_system_name` to the exact triple in the catalogue for each target,
for example `{"linux-x86_64": "x86_64-unknown-linux-musl"}`.

### Use a published runtime

The [runtime release](https://github.com/bazel-contrib/toolchains_llvm/releases/tag/llvm-runtimes-23.1.8-20261229)
contains independent Linux archives for x86-64 and AArch64, plus the
Darwin arm64 archive. All six Linux base packages include FatLTO libc++
and libc++abi. The sanitizer packages use native code. With Bzlmod and
hermetic-LLVM 23.1.8.1, a single label on the toolchain selects the glibc
base runtime, its native C sysroot and its sanitizer variants. Choose the
oldest deployment system you intend to support. The example targets glibc
2.28, including when run on a machine with newer glibc. For a glibc 2.39
baseline set `runtime_variant = "glibc-2.39"`.

```starlark
llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.8.1",
    use_builtin_llvm_distributions = False,
    extra_llvm_distribution_files = [
        "@toolchains_llvm//toolchain/distributions:hermetic_llvm.jsonc",
    ],
    runtime_catalog = "@toolchains_llvm//toolchain/distributions/runtimes:23.1.8.json",
)
use_repo(llvm, "llvm_toolchain")
register_toolchains("@llvm_toolchain//:all")
```

| Linux configuration                | Runtime selection                                                         |
| ---------------------------------- | ------------------------------------------------------------------------- |
| Default glibc                      | Base built from source                                                    |
| `--features=asan`                  | ASan with libFuzzer                                                       |
| `--features=tsan`                  | TSan                                                                      |
| `--features=msan`                  | MSan with instrumented libc++ and libc++abi                               |
| `--features=ubsan`                 | Standalone UBSan                                                          |
| `--features=asan --features=ubsan` | ASan with UBSan handlers                                                  |
| musl base                          | Set `runtime_variant = "musl-1.2.6"` with a matching triple and C sysroot |

Choose the baseline for the **oldest deployment system**. For example,
both profiles can run on Ubuntu 24.04, but a glibc 2.39 binary may require
symbols that Ubuntu 22.04 lacks.

| Linux family             | Select 2.28  | Either 2.28 or 2.39 |
| ------------------------ | ------------ | ------------------- |
| Ubuntu LTS               | 20.04, 22.04 | 24.04, 26.04        |
| Debian                   | 11, 12       | 13                  |
| RHEL (UBI) and AlmaLinux | 8, 9         | 10                  |
| SUSE Linux Enterprise    | 15 SP7       | 16.0, 16.1          |
| Amazon Linux             | 2023         |                     |

These are libc compatibility examples. CPU instructions, kernel interfaces
and other linked libraries can impose additional requirements.

The curated release uses one file, `23.1.8.json`. Its schema version 3
`variants` map groups pins by ABI, then profile, then target. For example,
`variants["glibc-2.28"]["asan"]["linux-x86_64"]` holds the URL, SHA-256 and
compatibility metadata for that package. Each pin records its actual LLVM
runtime version. The release index lists only catalogue filenames.

Existing standalone catalogues (schemas 1 and 2) remain supported. Their
optional `sanitizer_catalogs` map refers to sibling files in the same Bazel
package. Both layouts register profiles like `llvm.feature_override` tags
for the listed Linux targets. Pass each feature as a separate Bazel option.
The UBSan entry matches `["ubsan", "-asan"]` so a combined ASan+UBSan build
downloads just the ASan package for the target. Other sanitizer combinations
are unsupported.
Keep other override conditions disjoint, for example
`features = ["thin_lto", "-asan", "-tsan", "-msan", "-ubsan"]`. To manage the selection
yourself, use a single-profile catalogue. The extension
does not recursively register profiles from feature overrides.

Bazel fetches only archives required by the selected configurations.
Uninstrumented build tools can additionally need the base runtime. Each
profile contains its own headers and libraries, so CI does not have to
assemble overlays or build libc++. Switching sanitizers changes compiler
options and creates distinct application cache entries. The same disk cache
can serve all profiles. Keep the repository cache separate if CI should
download the compiler and runtime on each fresh runner.

### Download a runtime for reuse

In a consumer workspace, run the following command with the same Bazel
configuration and features you use for the build. Substitute the repository
name from your `llvm.toolchain` declaration if it differs.

```bash
bazel run @llvm_toolchain//:export_runtime -- --output=dist
bazel run --features=asan @llvm_toolchain//:export_runtime -- --output=dist
```

The target exports one selected archive and its standalone JSON pin. The
archive retains its original SHA-256 and the JSON retains the source URL.
Relative output paths start at the workspace root. Export requires Python 3
and refuses to overwrite different files. Bazel can reuse the download from
its repository cache. Normal builds do not run the exporter or compile a
missing runtime. The target is available for catalogued standalone runtimes.
For other platforms or profiles, use the
[release table](https://github.com/bazel-contrib/toolchains_llvm/releases/tag/llvm-runtimes-23.1.8-20261229)
to download an archive and its JSON pin directly.

To mirror the archive, change the URL in a copy of the companion JSON to
the new HTTPS or absolute `file://` location. Keep the pinned SHA-256.
Use `extra_runtime_catalogs` for an additional base package or
`runtime_catalog` for a manually selected profile.

### Produce the archive once

The ordinary distribution refresh only updates compiler and linker pins.
In a **toolchains_llvm checkout**, the release workflow and local producers
use the same Bazel command. Here the development repository selects the
producer directly, so it can create the first package for a new ABI without
an existing runtime catalogue. It emits a `.tar.zst` and a companion JSON
catalogue. The standalone `utils/update_distributions.sh runtime` command
accepts the same producer arguments.

```bash
# Repack the official Linux binary release.
bazel run @llvm_toolchain//:export_runtime -- --version 23.1.8 --revision 1 \
  --distdir /tmp/llvm-inputs --output dist/llvm-runtime

# Or build on a native Linux host with the pinned hermetic-LLVM compiler.
bazel run @llvm_toolchain//:export_runtime -- --version 23.1.8 --glibc-version 2.28 \
  --from-source --compiler-package 23.1.8.1 --jobs 4 \
  --distdir /tmp/llvm-inputs --output dist/llvm-runtime
```

The default target is Linux x86-64. Pass `--triple aarch64-unknown-linux-gnu`
for Linux AArch64. Use Python 3.9+, GNU tar, xz and zstd. Source builds also
need CMake, Ninja and a native Linux development environment. Source builds
produce position-independent static libraries so that Bazel can also link
them into shared libraries for dynamically linked tests. The updater
checks the binary pins from the distribution catalogues. Both paths fetch
the matching LLVM source release for licenses and record the input URLs and
digests in `runtime.json` inside the archive. Pass `--source-sha256` to pin
the source directly. Otherwise the updater uses GitHub's release asset digest.
A populated `--distdir` and explicit source hashes allow offline production.
Use a new revision for any change to an existing package.

Pass `--fat-lto` to a Linux base source build to include native code and
LLVM bitcode in every member of `libc++.a` and `libc++abi.a`. The producer
checks both archives and records `"fat_lto": true` in the catalogue and
manifest. The unwinder, compiler-rt and startup objects remain native.
Ordinary links use the native code. For full LTO, build with
`--features=fat_lto_objects` and set `features = ["fat_lto_link"]` on
the release binary or shared library. Tests can still link natively.

For a GNU/Linux deployment baseline, build from source with
`--glibc-version 2.28` (Debian 10) or `--glibc-version 2.39` (Ubuntu 24.04).
The standalone sysroot rule still defaults to Debian 12 (2.36), also
available with `--glibc-version 2.36` for custom runtime production.
The producer uses `dpkg-deb` to extract the same pinned packages that Bazel
extracts for the consumer. The selected version is an upper bound on the
glibc symbols required by the test binaries. Choose a version no newer
than the oldest deployment system, even on a newer build machine.
Check the final application and its other shared libraries separately.

For example, `llvm-runtime-23.1.8-x86_64-linux-glibc-2.28-base-r1.tar.zst`
is revision 1 of the base runtime for that target, libc and LLVM release.
The matching catalogue selects both the C++ runtime and the C sysroot for
native builds. An explicit `llvm.sysroot` takes precedence. For cross builds,
set `glibc_version` on `glibc_sysroot` to the same version as the runtime
and supply its `//sysroot:sysroot` target via `llvm.sysroot`. Repacking
upstream binaries cannot change their original deployment baseline.

Use `--from-source --triple x86_64-unknown-linux-musl` or
`--from-source --triple aarch64-unknown-linux-musl` for a musl base package.
The runtime builder and automatic native selection both read
[`toolchain/musl.json`](../toolchain/musl.json). Its archive pins and
[configurable patch list](musl-sysroots.md) identify the C library
independently of the LLVM revision. The C sysroot stays separate from the
runtime archive. Sanitizer profiles currently require glibc.

### Select the runtime

Copy the generated JSON file into a Bazel package, for example as
`//:runtime.json`. Its default URL references the producer's local archive.
For a shared catalogue, set `--base-url` to an HTTPS directory when producing
it, or change only the archive URL after copying the bytes to a mirror.

```starlark
llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.8.1",
    use_builtin_llvm_distributions = False,
    extra_llvm_distribution_files = [
        "@toolchains_llvm//toolchain/distributions:hermetic_llvm.jsonc",
    ],
    runtime_catalog = "//:runtime.json",
)
use_repo(llvm, "llvm_toolchain")
register_toolchains("@llvm_toolchain//:all")
```

Individual versioned libc pins use `schema_version` 2 in both the standalone
catalogue and archive manifest. The schema 3 release catalogue groups these
pins without changing the archive manifests. Older toolchains reject these pins instead of silently
falling back to the host C library. Unversioned pins continue to use
schema 1. Merge only same-schema generated
`target_runtimes` maps to serve both architectures from one file. Each
`linux-x86_64` or `linux-aarch64` entry pins a URL, SHA-256, version, revision,
target triple, libc++ ABI, profile and exact `compatible_compilers` list.
Bazel checks those fields against the package manifest. A standalone mapping
overrides the compiler catalogue's mapping for the same target.
`target_toolchain_roots` still wins. Leave the standard library at
`builtin-libc++`.

#### CPU-specific runtimes

Today, each catalogue pins one archive per target. If you build several
CPU variants, keep them in separate catalogues and select the desired one
with `runtime_catalog`. Choose a runtime that can run on the oldest CPU you
deploy to. Configure application flags such as `-march` and `-mtune` separately.

**TODO** — If a catalogue offers multiple CPU variants for the same target,
LLVM version, libc and sanitizer profile, consider two optional per-target
selectors. `runtime_cpu_levels` would limit eligible archives by instruction
set (for example, x86-64-v3). `runtime_cpu_tunes` would express a tuning
preference (for example, `znver5`) among compatible archives. Both names are
proposals only. Selection would leave application compiler and linker flags
unchanged.

### Use different LLVM versions

The fourth component of `llvm_version` pins the compiler package revision.
Runtime revisions are independent. By default the runtime accepts exactly
its compiler-rt release. Pass `--compatible-compiler X.Y.Z` once for each
additional LLVM version you have verified with this runtime. All entries must
match the compiler-rt major version. Changing the JSON allowlist alone
will fail the manifest check.

Clang's profiling and sanitizer instrumentation can change between majors.
For example, use libc++ 22 with Clang 23 by packaging compiler-rt 23 with it.

```bash
bazel run @llvm_toolchain//:export_runtime -- --version 22.1.8 \
  --compiler-rt-version 23.1.8 --output dist/llvm-runtime
```

This uses the selected production method for both releases. The second
source pin is `--compiler-rt-source-sha256`. The resulting catalogue records
`compiler_rt_version` separately. Its major must match every allowed compiler.
Test the actual pairing before distribution, including the target glibc
baseline and the features used in production.

### Sanitizers and caching

The base package omits sanitizer runtimes. Generate a separate package with
`--profile asan`, `lsan`, `tsan`, `ubsan`, `rtsan` or `msan`. For standalone
`--features=ubsan`, select the UBSan package. For
`--features=asan --features=ubsan`, select the ASan package. It includes
the UBSan C++ handlers for explicit `-fsanitize=vptr` checks and libFuzzer for
`-fsanitize=fuzzer` and `-fsanitize=fuzzer-no-link`. Both the ASan pin and
the archive manifest declare `"asan_ubsan": true`. Earlier ASan pins without
this field continue to support ASan alone. When adding the handlers to a
published package, use a new packaging revision.

MSan requires `--from-source --compiler-package X.Y.Z.R`.
It instruments libc++ and libc++abi and keeps the unwinder usable by the
sanitizer's stack tracing code. For example, add the following override before
`use_repo` to select a generated MSan catalogue with `--features=msan`.

```starlark
llvm.feature_override(
    name = "llvm_toolchain",
    features = ["msan"],
    targets = ["linux-x86_64"],
    runtime_catalog = "//:runtime-msan.json",
)
```

Use the default relative paths for lazy downloads. Bazel can read the pins
for every variant while fetching only the selected runtime. Keep the same
compiler across variants when possible. Configuration reads each compiler's
metadata, so a separate compiler override can download a full LLVM distribution
even when that variant is inactive. Absolute paths require resolving
repository directories during configuration.

A feature override that inherits the compiler archive also reuses the
runtime repository when its catalogue, ABI, profile and `cache_libcxx_modules`
match the base toolchain. Changing only `cache_libcxx_modules` keeps the
compiler and creates a separate runtime repository. A shared repository
cache can supply the same pinned archive to both. PGO training and
optimization reuse the same downloads. Restore the Bazel
repository cache and module lockfile on fresh runners to build offline.
Git-based module overrides need their own local copies.

### Cache consumer modules separately

For Bazel 9, the [C++23 module targets](../README.md#libc-standard-library-modules)
compile the archive's `std.cppm` and `std.compat.cppm` interfaces on demand.
They follow the selected target runtime and feature overrides. Use a
repository label for an explicit runtime root to access its module targets.
Filesystem paths support ordinary C++ builds without module aliases. PCMs depend on
the actual compiler, flags, sysroot and configuration. Never copy PCMs into
the runtime archive.

For a small CI cache, use independent paths and save only the disk cache.

```bash
bazel build //:app --experimental_cpp_modules \
  --cxxopt=-std=c++23 --disk_cache="$HOME/.cache/bazel-disk" \
  --repository_cache="$HOME/.cache/bazel-repo"
```

The default `cache_libcxx_modules = False` applies Bazel's `no-cache` tag
only to the two standard-library targets. The same output base can reuse
their outputs locally. A fresh runner rebuilds them while reusing cached
application modules, object files and links. Set `cache_libcxx_modules = True`
on `llvm.toolchain` to let Bazel cache the standard-library actions too.

Keep the repository cache, extracted external repositories and output base
outside the saved directory. A fresh runner then needs download access or
a separate source for the pinned dependencies. Other dependencies compiled
by the build remain eligible for the disk cache. Remote execution services
may also store input files in their content-addressable storage.

### Verify and publish

On native Linux with Bazel 9, jq and binutils, run the consumer test against
the generated JSON next to its archive.

```bash
tests/scripts/run_runtime_tests.sh \
  dist/llvm-runtime/llvm-runtime-23.1.8-x86_64-linux-glibc-2.28-base-r1.json 23.1.8.1
```

The test checks C++23 headers, typed exception handling and the actual linker
inputs. The glibc base tests exercise shared libraries, ThinLTO and both
PGO passes. The musl tests run static binaries directly and dynamic binaries
with the sysroot's loader, including C++23 module consumers. Each test repeats
with a fresh output base, downloads disabled and only the shared repository
cache. The [LLVM runtime workflow](../.github/workflows/runtime.yml)
runs natively on x86-64 and AArch64. Each architecture tests the base,
ASan, TSan, MSan and UBSan profiles for both glibc versions, plus musl base.
The UBSan and combined ASan+UBSan tests check signed overflow and invalid
C++ downcasts. The combined test also checks for a heap buffer overflow.
The glibc checks inspect the headers and ELF symbol versions and run
the base executable under the target loader as well as the runner's loader.

PRs that change the producer, its inputs or the runtime tests trigger
builds for the affected platforms. Maintainers can
[request the full matrix](../CONTRIBUTING.md#request-runtime-builds) with `/build-runtimes`.
PR runs retain each archive and JSON catalogue as a workflow artifact
for 14 days under `llvm-runtime-<arch>-<variant>`. For example, to try the
source build on Linux x86-64, set
`RUN_ID` to the numeric ID after `/actions/runs/` in its URL, then run

```bash
runtime_dir="$(mktemp -d)"
gh run download "$RUN_ID" --name llvm-runtime-x86_64-glibc-2.28-base --dir "$runtime_dir"
tests/scripts/run_runtime_tests.sh "$runtime_dir"/*.json 23.1.8.1
```

The test reads the adjacent archive. To use a PR artifact in another project
before publication, change the URL in a copy of its JSON to the local
`file://` URL. Keep the SHA-256 from that same build. Native source builds
can differ across build hosts. Manual runs retain artifacts for the
repository's default period.

The maintainer who dispatches publication owns verification and recovery.
Set `RELEASE` in the workflow to `llvm-runtimes-<LLVM version>-YYYYMMDD`.
Create a matching non-latest GitHub release with the UTC publication date
in the title. Reserve `vMAJOR.MINOR.PATCH` tags for toolchains_llvm releases.
Before dispatch, coordinate with other release maintainers to leave the
runtime tag, release and assets untouched through verification
and any retries. Set the repository variable `PUBLISH_LLVM_RUNTIMES` to
`true` and dispatch from `master` against the existing release.
Clear the variable afterward to return to artifact-only runs.

The job verifies each archive against its pin and binds uploads
to the release ID it inspected. It uploads the archives before their catalogues
and refuses to replace completed assets. After comparing all public files
with the tested artifacts, it checks the release ID and all GitHub asset
digests in one response. That check describes the release at that instant.
The job also combines the verified JSON pins into a single release catalogue
and uploads it, the index and the draft release notes as the
`runtime-catalogue-<version>` workflow artifact. Review the pins before
committing them. To reproduce this step locally, download the same run’s
package artifacts into an empty directory.

```bash
verified="$(mktemp -d)"
gh run download "$RUN_ID" --pattern 'llvm-runtime-*' --dir "$verified"
utils/update_distributions.sh runtime-catalogues --version 23.1.8 "$verified" \
  --release-tag llvm-runtimes-23.1.8-20261229 --run-id "$RUN_ID" --notes "$verified/notes.md"
```

The updater checks the digest of every archive and JSON file against the
public release before writing any catalogue. It prints a title and writes
a Markdown table with the verified archive and JSON links for every target.
Review the notes and use them for the runtime release. The `rN` suffix
identifies the immutable package revision within an LLVM version, CPU, C library
version and profile.
Keep the assets in place while consumers use their pins.

A failed job can leave a catalogue publicly visible with its archive missing.
The dispatching maintainer should flag the affected pin as unavailable and
rerun the failed publish job on the same run to restore missing files from
the original tested artifacts. The job removes only an empty `starter`
record with the exact asset name after rechecking its ID and status.
If the artifacts have expired, restore only bytes matching the original
pin from a verified copy. If those bytes are unavailable or a completed
asset conflicts, publish a new revision and direct consumers to its verified
catalogue.
