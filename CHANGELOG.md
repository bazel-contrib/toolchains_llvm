# Changelog

Versions below refer to **toolchains_llvm**, not LLVM or Bazel. Historical
entries record notable user-facing feature introductions, checked against
the first release tag containing their implementation. They are not an
exhaustive list of fixes, dependency updates, or newly catalogued LLVM archives.
See the [GitHub releases](https://github.com/bazel-contrib/toolchains_llvm/releases)
for release artifacts and the [README](README.md) for configuration and requirements.

## 2.0.0

### Standalone Linux runtimes

- Select prebuilt Linux x86-64 or AArch64 runtimes with the
  [LLVM 23.1.8 catalogues](docs/distribution-catalogues.md#use-a-published-runtime).
  Target glibc 2.28 or 2.39 and select ASan, TSan, MSan or UBSan with
  Bazel features. A separate base runtime supports musl 1.2.6.
- Pair a compiler-only distribution with a checksum-pinned `runtime_catalog`
  for libc++, libc++abi, libunwind and compiler-rt. Native builds keep
  the compiler's runtime unless a separate runtime is explicitly selected.
- Use [the runtime updater](docs/distribution-catalogues.md#standalone-linux-runtimes)
  to repack LLVM releases or build target libraries from source.
- Build `std` and `std.compat` on demand with Bazel 9. Keep the provided
  module outputs out of the CI disk cache by default and opt in with
  `cache_libcxx_modules = True`.

### Selective FatLTO on Linux

- Share native code and LLVM bitcode in C and C++ objects with
  `--features=fat_lto_objects`. Mark release binaries and shared libraries
  with `features = ["fat_lto_link"]` for full LTO using bundled LLD by default.
  Bazel's ThinLTO pipeline and the ASan, MSan and TSan features take precedence.

### Optional Linux linkers

- Use `--features=test_link_mold` to link `cc_test` executables natively with
  catalogued mold. Set `test_mold_version` to choose the test linker version.
- Supply `fat_lto_llvmgold` to use mold for marked release links. Its
  `fat_lto_mold_version` setting is independent of the test linker.

### Bzlmod-only installation

- Remove legacy WORKSPACE dependency setup and integration fixtures. Configure
  LLVM through the module extension; existing compiler, linker, root/sysroot and
  feature-override controls remain available. See the
  [migration guide](docs/migration-2.0.0.md).
- Preserve absolute target-runtime roots through
  `llvm.target_toolchain_root(path = ...)`, matching the existing requirement
  that execution and target roots both use absolute paths.
- Remove Bazel 7 testing, retaining Bazel 8/9 and testing `latest` separately
  when it resolves to a different binary. This CI change does not independently
  raise the module's declared minimum Bazel version.

### GNU glibc packages and LLVM libc overlay

- Assemble a sysroot from individual GNU glibc runtime and development
  packages with `glibc_sysroot`. Use pinned Debian 12 packages or supply
  custom package URLs and checksums.
- Add `llvm.libc_overlay` to link a supplied LLVM libc overlay archive on
  Linux x86-64 or AArch64 while retaining the target's system libc fallback.

### CI coverage and resource use

- Consolidate 113 workflow allocations into 31, including three native macOS
  jobs instead of 38. Preserve unique scenarios, port manual mold configuration
  to Bzlmod, and retain both pre-Merkle and Merkle runtime/header input checks.
- Execute GNU/Linux cross-built binaries under the matching sysroot loader and
  QEMU where needed, rather than checking only ELF architecture in CI.
- Record results and logs per scenario, continue independent checks after a
  failure, and validate required-gate wiring and the native macOS job budget.
- Bound Bazel resources, reclaim task-owned extractions after each scenario,
  share checksum-keyed compressed downloads within a group, and remove the
  Wasm test's global repository-cache deletion.

### Build fixes

- Fix a 1.15.0 regression where registering a toolchain downloaded its LLVM
  distribution even if the build never used that toolchain.

### Darwin cross-compilation and execution

- Compile Objective-C and Objective-C++ in macOS `objc_library` targets with
  LLVM, including ARC and non-ARC sources, and link SDK frameworks into C++
  consumers ([#662](https://github.com/bazel-contrib/toolchains_llvm/issues/662)).
- Add an optional, checksum-pinned macOS arm64 SDK and Kido execution example,
  exercised on both native macOS and Linux. Verify C/C++ static archives,
  exceptions, output/exit behavior and a source-built Darwin generator whose
  output is consumed by a host C++ build. No guest/SDK dependency is added to
  ordinary toolchain use. See the [guide](docs/darwin-linux.md).
- Keep the optional Kido guest's emulated clock aligned with host time through
  a pinned source CLI patch. Verify the real runtime input and repeated guest
  execution without retrying failed payloads; retain the released runner and
  its sandbox/VM cleanup.
- Select SDK libc++, Mach-O linker flags and the bundled Darwin archiver by
  target platform, including Linux-to-Darwin cross-compilation. Retain all
  existing native macOS scenarios while adding Linux guest coverage.

### libc++ ABI v2

- Add a Linux runtime packaging script and a tested `llvm.target_toolchain_root`
  example for LLVM 23.1.5's unstable libc++ ABI, including size-based vectors.

## 1.15.0

### Distribution profiles

- Add optional catalogue-header metadata for archive platform mappings, layouts,
  feature requirements and standard-library restrictions, with explicit errors
  for incompatible configurations during toolchain selection.
- Support compiler-only packages without bundled C++/compiler runtimes or
  auxiliary tools. Add an opt-in, checksum-pinned hermetic-llvm 23+ catalogue:
  Linux uses host/sysroot libstdc++/libgcc; macOS uses Apple SDK libc++.
  The supplied compiler-only runtime profile excludes sanitizers; separately
  supplied target runtimes are validated independently.
- Retain release-qualified package identities and original checksums when
  providers rebuild the same LLVM version. Package revisions are separate from
  compiler versions: an exact fourth numeric component pins a package revision
  without changing the compiler configuration. Extend the updater to discover
  stable hermetic-LLVM packages, retain older revisions and reject changed
  checksums for existing release URLs.
- Add an opt-in MSan catalogue pairing LLVM 22.1.8 with checksum-pinned,
  instrumented libc++ for Linux x86_64 and AArch64, including cross-compilation
  with a configured target sysroot. Catalogue runtime archives supply target
  compiler-rt/builtins, headers and libraries independently of execution tools.
  Generic header overlays follow the compiler's exact version/platform;
  MSan-only profiles require the `msan` feature and GNU target environments.

## 1.14.0

### Sysroots and toolchain selection

- Add per-target `libstdcxx_include_dirs`, `gcc_lib_dirs` and `gcc_crt_dirs`
  path templates for sysroot layouts such as Buildroot. Templates support
  `{version}`, `{multiarch}` and `{triple}`; the existing `debian` and `yocto`
  presets keep their paths. Unknown `cxx_include_layout` values now fail instead
  of silently using the Debian layout.
- Feature overrides that explicitly select an LLVM distribution now drop
  inherited `toolchain_roots` and `target_toolchain_roots`. Explicit replacement
  roots belong to the selected variant; linker/flag-only overrides retain the
  inherited roots. Sysroots remain independently configured.
- Respect `supported_platforms` exclusions before configuring or downloading
  LLVM, allowing other toolchains to serve excluded execution hosts. Document
  and test exact OS/architecture matching and host-compiler fallback.

### Build fixes and efficiency

- Reduce remote-execution inputs by staging only the LLVM tool binaries needed
  by each action, while preserving shared-library inputs. Darwin archive
  actions include the `llvm-libtool-darwin` binary they execute.
- Pass Darwin SDK paths through `-isysroot` for compilation and linking, so
  Clang reads `SDKSettings.json` and records the actual SDK version rather than
  the deployment target in Mach-O binaries.
- Resolve module-map paths from the execroot to prevent path growth across
  deep dependency graphs from breaking `layering_check`.

### Archive updates and selection

- Add mold 3.1.0 for Apple Silicon Macs. Darwin targets use the beta Mach-O
  linker `ld64.mold`, while Linux targets continue to use the ELF linker.
- Add checksum-pinned LLVM 23.1.6 and 23.1.7 archives for Linux ARM64/x86_64
  and Windows ARM64/x86_64, retaining both xz and zstd metadata. These updates
  do not add macOS archives; existing versions remain available.
- Prefer zstd archives on Bazel 9.3.0 and newer stable releases, and Bazel 10
  rolling releases from `10.0.0-pre.20261001.2`, which support LLVM's large zstd
  window. Older Bazel versions retain xz/gzip selection. Explicit archive
  selections are unchanged.

### Updated dependencies and publishing

- Replace the Bzlmod dependency on `aspect_bazel_lib` 2.x with `bazel_lib`
  3.8.0, retaining the apparent repository name `aspect_bazel_lib`, and raise
  `tar.bzl` to 0.10.9. This avoids eagerly downloading bats-core in builds that
  do not use it.
- WORKSPACE dependencies: `rules_cc` 0.2.29, `apple_support` 2.13.0 and
  `bazel_features` 1.57.0.
- Update test dependencies, including `rules_python` 2.5.2, WORKSPACE
  `bazel-lib` 3.9.0 and `rules_java` 10.0.0, `rules_shell` 0.10.0, and
  mold 2.42.1.
- Update the BCR publishing workflow to `publish-to-bcr` 1.7.0.

## 1.13.0

### Migration required for prerelease selectors

- `first` / `latest` prerelease selection now requires an explicit opt-in;
  specifying an RC in a requirement no longer suffices. Exact pins are unchanged.
  See the [1.13.0 migration guide](docs/migration-1.13.0.md) for the required
  flags, range choices, and changed RC ordering under SemVer.

### Version selection

- Shared expression-based LLVM and linker version selectors, including
  `major`, `minor`, and `patch` constants, function expressions, wildcards,
  and compatible-release comparisons. Candidates must have an artifact for
  the execution platform before version selection.
- Environment-derived linker versions through `getenv(NAME,fallback)`, matching
  LLVM version selection.
- Independent prerelease policies in feature overrides; linker-only policy
  changes can reuse the base LLVM archive.

### LLVM distributions

- Add checksum-pinned LLVM 23.1.5 archives for Linux ARM64/x86_64, macOS ARM64,
  and Windows ARM64/x86_64. Both xz and zstd metadata are retained; automatic
  selection continues to use xz. Existing LLVM and mold entries are preserved.

### Dependencies and publishing

- WORKSPACE dependencies: `rules_cc` 0.2.27, `apple_support` 2.11.0, and
  `bazel_features` 1.54.1.
- Test dependencies, including `rules_python` 2.4.6, `rules_go` 0.65.0,
  `rules_foreign_cc` 0.17.0, `rules_rust` 0.75.0, BoringSSL 0.20261020.0,
  and WORKSPACE `aspect_bazel_lib` 3.8.0.
- BCR publishing workflow to `publish-to-bcr` 1.6.0.

## 1.12.0

- Add checksum-pinned LLVM 23.1.4 archives for Linux ARM64/x86_64, macOS ARM64,
  and Windows ARM64/x86_64. Both xz and zstd metadata are retained; automatic
  selection continues to use xz. Existing LLVM and mold entries are preserved.
- Fix remote execution of dynamically linked LLVM tools: wrappers execute
  auxiliary tools from their original distribution paths, preserving relative
  shared-library lookup. Downloaded distributions supply the relevant LLVM,
  Clang, and libc++ shared libraries as tool inputs.
- Explicit `archive_flags`, `link_libs`, optimization/debug/fastbuild flags,
  coverage flags, and `unfiltered_compile_flags` replace their corresponding
  defaults. Use the corresponding `extra_*` attribute where available for
  additive behavior. `compile_flags`, `cxx_flags`, and `link_flags` still append
  to their computed defaults.
- Use `-fstack-protector-strong` instead of `-fstack-protector` by default.
- Report Linux `target_libc` as `glibc` instead of `glibc_unknown`.
- Upgrade `mboworks_bzl` to 0.8.0 and the WORKSPACE test dependency Google
  Benchmark to 1.10.0. The new selector expressions and explicit prerelease
  controls are introduced in 1.13.0, not in this dependency upgrade.

## 1.11.3

- Recognize LLVM 23.1.3's bundled macOS linker fix. The SDK/TAPI warning now
  applies only to LLVM 23.1.0 through 23.1.2, not all LLVM 23 releases.
- Update WORKSPACE dependencies to `apple_support` 2.10.1 and `bazel_features`
  1.52.0, and test dependencies to `rules_python` 2.4.2 and `rules_go` 0.64.2.

## 1.11.2

- Honor the empty-key fallback in `conly_flags` for every target, matching the
  other flag attributes. These flags apply to C compilation only, not C++.
- Preserve existing linker catalogue versions and execution platforms during
  distribution updates, including mold 2.41.0. The BCR version and three newest
  stable mold releases determine which entries to refresh, not which to retain;
  removing an existing entry requires an explicit change.
- Add checksum-pinned LLVM 23.1.3 archives. Both xz and zstd metadata are retained;
  unsupported zstd archives remain excluded from selection.
- Add mold 3.0.0 for Linux ARM64 and x86_64. Unconstrained mold `latest` now
  selects 3.0.0; previously catalogued versions remain available for exact pins.
- Update `rules_cc` to 0.2.26 in WORKSPACE and test configurations, and
  `rules_python` to 2.4.1 in the test configurations.

## 1.11.1

- Select the matching LLVM `libLTO.dylib` by absolute path when linking on
  macOS. Apple's linker in Command Line Tools 26.2 otherwise ignores Clang's
  relative plugin path and uses its older library, failing to read newer LLVM
  ThinLTO bitcode. Native links retain explicit user-provided LTO libraries;
  compile-only actions, LLD, and non-Darwin targets are unchanged.

## 1.11.0

### Added

- Generic, checksum-pinned downloadable linkers selected by name through
  `linker`, with `linker_version` / `linker_versions` supporting exact versions
  and `first` / `latest` requirements. The built-in catalogue initially contains
  mold; other linker names can be supplied through inline or JSONC catalogues.
- Linker catalogue controls, including custom entries, disabling the built-in
  catalogue, and the `linker_features` capability list.
- Optional mold version inference from an explicitly injected mold Bazel
  module. Depending on that module is not required to use a catalogued mold
  release with an explicit version or requirement.
- Feature-based toolchain overrides with signed predicates such as
  `features = ["thin_lto", "-msan"]`, optional target filters, default fallback,
  ambiguity checks, and configurable merge/reset behavior. Matching uses
  configuration-level `--features` / `--host_features`, not rule-local features.
- Linker-managed macOS ThinLTO through configuration-level `--features=thin_lto`,
  including independent `--host_features` handling for build tools. Linux's
  existing distributed ThinLTO path is unchanged.
- Python-based distribution updater that refreshes both the LLVM catalogue and
  the mold catalogue, retaining the BCR mold version and the three newest stable
  releases. `utils/update_distributions.sh` remains the shell entry point.

### Fixed

- Retain xz, zstd, and gzip archive metadata, but automatically select only xz
  or gzip until Bazel can extract LLVM's large-window zstd archives. Both
  distribution helper scripts now retain all formats instead of dropping xz
  when an equivalent zstd asset exists.
- Warn when LLVM 23 on macOS uses its bundled linker with the known SDK/TAPI
  incompatibility, suggesting the native `auto` linker override.
- Include `libLTO.dylib` in Apple linker sandbox inputs and omit redundant `-lm`
  on macOS.
- Apply MSan instrumentation to C compilation as well as C++, and fail loudly
  when MSan is requested on an unsupported target, including macOS.
- Correct the README's archive-selection policy and distribution updater
  dependencies; exercise both distribution scripts in Linux/macOS CI.

## [1.10.0](https://github.com/bazel-contrib/toolchains_llvm/tree/v1.10.0)

- Configurable linker selection: empty/default for the linker bundled with
  LLVM, `auto` for the execution platform's native linker, or an explicit
  absolute path.

## [1.9.1](https://github.com/bazel-contrib/toolchains_llvm/tree/v1.9.1)

- Experimental C++ named modules, including `clang-scan-deps` integration.

## [1.9.0](https://github.com/bazel-contrib/toolchains_llvm/tree/v1.9.0)

- Explicit LLVM prerelease selection and prerelease-aware requirements.
- External JSONC distribution files and disabling the built-in LLVM catalogue.
- Direct zstd archive recognition.
- LeakSanitizer integration.

## [1.8.0](https://github.com/bazel-contrib/toolchains_llvm/tree/v1.8.0)

- JSONC distribution buckets and the named distribution helper scripts.
- Per-target toolchain roots through `target_toolchain_roots`.
- `extra_linker_files` and per-target extra-file extension tags.
- Expanded dynamic-libstdc++/Yocto sysroot layouts and SDK libc++ on Darwin.
- MSan with an instrumented libc++ overlay and the current sanitizer feature
  integration.
- Bare-metal RISC-V 64-bit targets.

## [1.7.0](https://github.com/bazel-contrib/toolchains_llvm/tree/v1.7.0)

- Custom rules-based C++ features via `extra_known_features` and
  `extra_enabled_features`.
- RISC-V 64-bit Linux targets.

## [1.6.0](https://github.com/bazel-contrib/toolchains_llvm/tree/v1.6.0)

- `first` / `latest` LLVM version requirements and environment-derived version
  requirements.
- Additive `extra_*` flag attributes.

## [1.5.0](https://github.com/bazel-contrib/toolchains_llvm/tree/v1.5.0)

- `extra_llvm_distributions`, including full URL/path entries.
- Header parsing and fastbuild compiler flags.
- Bare-metal x86-64 and RISC-V 32-bit targets.

## [1.4.0](https://github.com/bazel-contrib/toolchains_llvm/tree/v1.4.0)

- More convenience tool aliases.
- WebAssembly WASI Preview 1 and Linux ARMv7 targets.

## [1.3.0](https://github.com/bazel-contrib/toolchains_llvm/tree/v1.3.0)

- Initial `dynamic-stdc++` support.
- C-only compiler flags.
- Additional exported Clang tools/libraries.
- WebAssembly `wasm32-unknown-unknown` and `wasm64-unknown-unknown` targets.

## [1.2.0](https://github.com/bazel-contrib/toolchains_llvm/tree/v1.2.0)

- Custom platform constraints and optional libunwind linking.

## [1.1.0](https://github.com/bazel-contrib/toolchains_llvm/tree/v1.1.0)

- `llvm-profdata` support for coverage data merging.

## [1.0.0](https://github.com/bazel-contrib/toolchains_llvm/tree/1.0.0)

- Strict header dependencies through `layering_check`.
- Additional compiler sandbox inputs through `extra_compiler_files`.
- Explicit execution-platform configuration distinct from the configuring host.

## [0.9](https://github.com/bazel-contrib/toolchains_llvm/tree/0.9)

- Bzlmod integration.
- Per-host LLVM versions through `llvm_versions`.

## [0.8.1](https://github.com/bazel-contrib/toolchains_llvm/tree/0.8.1)

- Apple Silicon host support using LLVM 15 distributions.

## [0.8](https://github.com/bazel-contrib/toolchains_llvm/tree/0.8)

- `target_settings` for toolchain selection.
- An `llvm-symbolizer` target.

## [0.7](https://github.com/bazel-contrib/toolchains_llvm/tree/0.7)

- Per-platform download URLs/checksums and mirror configuration.
- C++ standard and standard-library selection, and flag overrides.
- Convenience `clang-format`, `llvm-cov`, and `omp` targets.

## [0.6](https://github.com/bazel-contrib/toolchains_llvm/tree/0.6)

- Bring Your Own LLVM through `toolchain_roots` and a separate LLVM distribution
  repository.
- Target-aware cross-compilation and AArch64 support.
- Authenticated downloads.
- Inheritance of Bazel's Unix toolchain configuration, including Linux ThinLTO.

## [0.4.4](https://github.com/bazel-contrib/toolchains_llvm/tree/0.4.4)

- Toolchain registration support.

## [0.4](https://github.com/bazel-contrib/toolchains_llvm/tree/0.4)

- Custom sysroots.

## [0.2](https://github.com/bazel-contrib/toolchains_llvm/tree/0.2)

- Automatic OS/distribution detection and explicit distribution selection.

## [0.1](https://github.com/bazel-contrib/toolchains_llvm/tree/0.1)

- Initial WORKSPACE-based LLVM toolchain.
- Explicit LLVM version selection.
- Absolute-path/sandbox configuration.

## Interpreting availability

- Introduction does not imply support for every Bazel version, LLVM release,
  platform, or later-added option. Consult the current README for requirements.
- Dynamic libstdc++ first appeared in 1.3.0; its expanded sysroot/Yocto support
  arrived in 1.8.0.
- MSan's instrumented-libc++ integration dates to 1.8.0. The C-instrumentation
  and unsupported-target fixes above do not make MSan a new 1.11.0 feature.
- Linux ThinLTO is inherited from Bazel/rules_cc, so its behavior also depends
  on those versions. The 1.11.0 addition is the macOS integration.
- Native and explicit-path linker selection shipped in 1.10.0. Downloadable
  catalogued linkers are a separate addition in 1.11.0.
- Zstd recognition arrived in 1.9.0; it does not guarantee that Bazel can
  extract every zstd archive. The 1.11.0 compatibility fix deliberately
  excludes zstd from automatic selection while retaining its metadata.
