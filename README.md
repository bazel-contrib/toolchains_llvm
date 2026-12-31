# LLVM toolchain for Bazel [![Tests](https://github.com/bazel-contrib/toolchains_llvm/actions/workflows/tests.yml/badge.svg)](https://github.com/bazel-contrib/toolchains_llvm/actions/workflows/tests.yml)

`toolchains_llvm` makes Clang and LLVM part of your Bazel build configuration.
Define the compiler your project needs, share that configuration across developer
machines and CI, and make toolchain upgrades deliberate, reviewable dependency
changes.

It automatically selects and downloads checksum-verified, prebuilt LLVM
distributions for supported platforms, or uses custom distributions and existing
installations you provide. Pin an exact version or follow a constrained release
range, and choose the bundled LLVM linker, a native linker, or a separately
downloaded linker such as mold.

Start with a straightforward C or C++ build, then extend the configuration for
sanitizers, ThinLTO, cross-compilation, or remote execution. Feature-based overrides
let specialized builds select different compiler versions, linkers, and runtime
settings without duplicating the entire toolchain configuration.

## Quickstart

This example uses Bazel 8 or 9 with Bzlmod, which is enabled by default. No
separate LLVM installation is needed. You still need your platform's development
environment: Xcode Command Line Tools on macOS, or the system C library's
development headers and libraries on Linux.

### Configure the toolchain

Add the following to `MODULE.bazel` in your project root (or create the file for
a new project):

```starlark
bazel_dep(name = "rules_cc", version = "0.2.29")
bazel_dep(name = "toolchains_llvm", version = "1.15.0")

llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.5",
)
use_repo(llvm, "llvm_toolchain")
register_toolchains("@llvm_toolchain//:all")
```

Bazel selects and downloads the checksum-verified LLVM archive for your execution
host. LLVM 23.1.5 has archives for Linux x86-64/ARM64 and macOS ARM64; Intel Mac
users must select another available LLVM version through
[`llvm_versions`](#per-host-architecture-llvm-version).

### Build your first target

For a new project, create `BUILD.bazel` next to `MODULE.bazel`:

```starlark
load("@rules_cc//cc:defs.bzl", "cc_binary")

cc_binary(
    name = "hello",
    srcs = ["hello.cc"],
)
```

Create `hello.cc` in the same directory:

```cpp
#include <iostream>

int main() {
  std::cout << "Hello from Clang " << __clang_major__ << '\n';
}
```

Build and run it from that directory:

```sh
bazel run //:hello
```

The program prints `Hello from Clang 23`. The first build downloads LLVM; later
builds reuse the cached distribution. No `CC`, `CXX` or `--config=clang` setting
is needed for this example.

In an existing project, keep your C/C++ targets and use the usual `bazel build
//...` or `bazel test //...` commands after configuring and registering the
toolchain.

Installation uses Bzlmod; legacy WORKSPACE setup is no longer supported.
See the [changelog](CHANGELOG.md) for feature availability,
and the [attribute reference](#customizations) for configuration options.
To use your own LLVM installation or archives, see [Bring Your Own LLVM](#bring-your-own-llvm).

<!-- Release notes template: .github/workflows/release_notes_template.txt -->

## Advanced Usage

Configuration snippets below extend the Quickstart's `MODULE.bazel` setup.
Merge the shown attributes into the corresponding `llvm.toolchain` declaration;
do not add a second declaration with the same name. `llvm_versions` replaces
`llvm_version`: remove the Quickstart's `llvm_version` when using a per-host map
or the environment-based map below. Set exactly one of these LLVM version attributes.

### Per host architecture LLVM version

LLVM does not come with distributions for all host architectures in each
version. In particular patch versions often come with few prebuilt packages.
This means that a single version probably is not enough to address all hosts
one wants to support.

This can be solved by providing a host/version map with a default version.
The example below selects `15.0.6` as the default version for all hosts not
specified explicitly, equivalent to setting `llvm_version = "15.0.6"`.
Two additional entries select a different version for the macOS hosts:

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_versions = {
        "": "15.0.6",
        "darwin-aarch64": "15.0.7",
        "darwin-x86_64": "15.0.7",
    },
)
```

### Customizations

The [LLVM extension](toolchain/extensions/llvm.bzl) defines the tags available in
`MODULE.bazel`. The [attribute definitions](toolchain/internal/repo.bzl) give
the types, defaults and descriptions behind `llvm.toolchain`.

- `common_attrs` covers execution platforms and archive selection.
- `llvm_repo_attrs` adds download settings such as `llvm_mirror` and `strip_prefix`.
- `_compiler_configuration_attrs` covers target-specific compilation and linking.
  For example, `compile_flags = {"": ["-Wextra"]}` appends `-Wextra` to the
  defaults for every target. `extra_compile_flags` appends more flags after
  those. `opt_compile_flags` replaces the default list for optimized builds.
- `llvm_config_attrs` adds linker selection and path handling. The extension
  removes internal settings and exposes some inputs through separate tags.
  Use `llvm.toolchain_root`, `llvm.target_toolchain_root` and `llvm.sysroot`
  for roots, matching the `name` of the toolchain.

Each toolchains_llvm release contains a snapshot of the LLVM distributions
known when it was published. You do not have to wait for another
toolchains_llvm release to use a newer LLVM release, an LLVM prerelease, or a
custom build. Add its archive names and SHA-256s to
`extra_llvm_distributions`, then select the version normally with
`llvm_version`.

For an official LLVM release that is not in the bundled table, archive
basenames are sufficient: the standard LLVM GitHub release URL is inferred.
The required SHA-256s can be obtained with
`utils/extra_distributions.sh -v <version>` (see
[Distribution data and scripts](#distribution-data-and-scripts) below):

```starlark
llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm", dev_dependency = True)
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "20.1.4",
    extra_llvm_distributions = {
        "LLVM-20.1.4-Linux-ARM64.tar.xz": "4de80a332eecb06bf55097fd3280e1c69ed80f222e5bdd556221a6ceee02721a",
        "LLVM-20.1.4-Linux-X64.tar.xz": "113b54c397adb2039fa45e38dc8107b9ec5a0baead3a3bac8ccfbb65b2340caa",
        "LLVM-20.1.4-macOS-ARM64.tar.xz": "debb43b7b364c5cf864260d84ba1b201d49b6460fe84b76eaa65688dfadf19d2",
        "clang+llvm-20.1.4-x86_64-pc-windows-msvc.tar.xz": "2b12ac1a0689e29a38a7c98c409cbfa83f390aea30c60b7a06e4ed73f82d2457",
    },
)
```

The same mechanism works for a prerelease that is newer than the distribution
snapshot. For example, the following configuration made 23.1.0-rc3 available
before it was bundled with toolchains_llvm:

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.0-rc3",
    extra_llvm_distributions = {
        "LLVM-23.1.0-rc3-Linux-ARM64.tar.xz": "02165e7811fcc015502f7be30f5887db0c8904947b3c620af4236e15f1669431",
        "LLVM-23.1.0-rc3-Linux-X64.tar.xz": "76ec17df0b0401d9427dbaf6403c2dfc5b5daeda1553566def4139418a35f1",
        "LLVM-23.1.0-rc3-macOS-ARM64.tar.xz": "d23dc0baf29225e2975447f29bbc98b4fc3779001e91adc4a5d7d95854681e79",
    },
)
```

Automatic `latest` and `first` selection excludes prereleases by default, including
when a requirement explicitly mentions a prerelease. Set `llvm_version_allow_prereleases = True`
to make matching LLVM prereleases eligible, or
`linker_version_allow_prereleases = True` for catalogued linkers, including mold. Exact pins
such as `llvm_version = "23.1.0-rc3"` select that release directly regardless of the
option.

`extra_llvm_distributions` is not limited to official LLVM artifacts. Its keys
may also be complete download URLs or absolute local paths, so internally
built, repackaged, or third-party LLVM distributions can be registered
directly. Alternatively, keep basename keys and use
`alternative_llvm_sources` to provide one or more mirror URL templates. In
either case, use the usual `LLVM-<version>-...` or
`clang+llvm-<version>-...` archive naming so version and host-platform
selection can recognize the distribution. An asset is usable for a requested
version only when its filename contains that logical version; LLVM
occasionally publishes platform assets under a different product version.

By default, extra distributions are merged with the bundled table. An extra
entry with the same basename replaces the bundled checksum; use a complete URL
or local path as the key to replace its source as well. Both `.tar.xz` and
`.tar.zst` assets are retained. Bazel 9.3.0 and newer prefer zstd, then xz,
then gzip; older Bazel versions select only xz or gzip because they cannot
unpack LLVM's large-window zstd archives.

On macOS, LLVM 23.1.0 to 23.1.2 require a linker override such as
`linker = {"darwin-aarch64": "auto"}` with current SDKs. Their bundled linker
is fixed in LLVM 23.1.3.
Older bundled linkers can also reject newer SDK architectures (for example,
LLVM 19 with SDK 27.3); select `auto` for native builds in that case.

Set `use_builtin_llvm_distributions = False` only when the bundled distribution
table must be ignored completely. It removes all bundled checksums and URLs
from version and host-platform selection; the toolchain can then select only
artifacts supplied through `extra_llvm_distributions` or
`extra_llvm_distribution_files`. This is useful for patched releases that
retain an upstream version, private allowlists, or configurations that must use
only explicitly declared artifacts. It is not needed merely to add a newer
release or prerelease. At least one matching extra distribution must be
provided when this option is disabled.

Downstream maintainers who patch or vendor toolchains_llvm itself can instead
put persistent bundle additions in
[`toolchain/distributions/extra.jsonc`](toolchain/distributions/extra.jsonc).
That file is intentionally empty upstream and is loaded after
`pre_github.jsonc`, `github_legacy.jsonc`, and `github.jsonc`, so an identical
key replaces the earlier checksum. Its `_meta.base_url` can also redirect the
entries it contains to a downstream release server. The file can be changed
in a fork or patched into the module with `single_version_override` or
`archive_override`. Unlike the `extra_llvm_distributions` attribute, which is
scoped to one toolchain declaration, `extra.jsonc` changes the bundled table
for every consumer of that patched toolchains_llvm source.

A workspace can keep its distributions in independent JSON or JSONC files
without patching toolchains_llvm. Export the files from a Bazel package and
pass their labels through `extra_llvm_distribution_files`:

```starlark
# config/BUILD.bazel
exports_files(["llvm_distributions.jsonc"])
```

```starlark
# MODULE.bazel
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "22.1.8",
    use_builtin_llvm_distributions = False,
    extra_llvm_distribution_files = [
        "//config:llvm_distributions.jsonc",
    ],
)
```

Here `use_builtin_llvm_distributions = False` makes the external file the
complete distribution set rather than an addition to the bundled set. Omit the
attribute when the file should merely extend or override bundled entries.

These files use the same schema as `extra.jsonc` and may also come from
another repository, for example
`@company_toolchains//llvm:distributions.jsonc`. Multiple files are merged in
list order; later files replace earlier checksums and covered URL templates.
The inline `extra_llvm_distributions` dictionary is merged last.

#### Compiler-only and constrained distributions

Catalogue headers can declare custom archive names/platform mappings, extraction
layout, required or excluded features, allowed standard libraries, and target ABI
environments. Compiler requirements and selected target-runtime requirements
are independent, so explicitly supplied target roots replace bundled-runtime
restrictions without bypassing compiler requirements. Requirements
are checked during toolchain selection in the consuming configuration; incompatible
settings produce an `INCOMPATIBLE LLVM DISTRIBUTION` error. See
[distribution catalogue profiles](docs/distribution-catalogues.md) for the schema
and MSan-specific configuration.

With Bzlmod, select the compiler and its prebuilt target runtime together.

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_source = "prefer-hermetic",
    llvm_version = "latest:major==23",
    glibc_version = "2.28",
)
```

`prefer-hermetic` considers only compatible hermetic compiler and runtime pairs
when at least one matches. On Linux, an explicit `glibc_version` or
`musl_version` requires a compatible pair. Omit the baseline to let
`prefer-hermetic` select official LLVM when no pair matches.
Use `hermetic` to require a pair. Omitting the source keeps the existing
catalogue behavior. See [automatic runtime selection](docs/distribution-catalogues.md#automatic-runtime-selection)
for per-platform overrides, musl and Darwin. For native musl, the
[sysroot manifest](toolchain/musl.json) lists the selected libc revision,
security patches and archive hashes. See [building and inspecting musl
sysroots](docs/musl-sysroots.md) to customize the patch set.

To [save the selected runtime](docs/distribution-catalogues.md#download-a-runtime-for-reuse)
and its SHA-256 pin for reuse, run
`bazel run @llvm_toolchain//:export_runtime -- --output=dist`. Use the
same build features and target platform as the application.

For manual configuration, use the opt-in catalogue to select checksum-pinned
[hermetic-LLVM compiler packages](https://github.com/hermeticbuild/hermetic-llvm/releases/tag/llvm-23.1.8-1).

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.8",
    use_builtin_llvm_distributions = False,
    extra_llvm_distribution_files = [
        "@toolchains_llvm//toolchain/distributions:hermetic_llvm.jsonc",
    ],
    stdlib = {"linux-x86_64": "stdc++", "linux-aarch64": "stdc++"},
    linker = {"darwin-aarch64": "auto", "darwin-x86_64": "auto"},
)
```

An optional fourth numeric component pins a package revision.
`llvm_version = "23.1.8.1"` selects hermetic-LLVM's `llvm-23.1.8-1` packages
while configuring compiler version `23.1.8`. Without that component, `23.1.8`
selects the highest catalogued revision. Older packages and checksums are retained.
See
[package versions and identities](docs/distribution-catalogues.md#package-versions-and-identities).

On Linux, the example above uses libstdc++ and libgcc from the host or sysroot.
For prebuilt **libc++** with hermetic-LLVM 23.1.8.1 on Linux glibc, replace
the `stdlib` setting with the following attribute on `llvm.toolchain`.

```starlark
runtime_catalog = "@toolchains_llvm//toolchain/distributions/runtimes:23.1.8.json",
```

This selects the glibc 2.28 deployment sysroot on native Linux builds.
Set `runtime_variant = "glibc-2.39"` to target glibc 2.39.
Bazel selects the base runtime or the matching `--features=asan`,
`--features=tsan`, `--features=msan` or `--features=ubsan` archive for x86-64
or AArch64. Combined `--features=asan --features=ubsan` uses the ASan archive.
Use `runtime_variant = "musl-1.2.6"` with a matching musl triple and C sysroot. The
[standalone runtime guide](docs/distribution-catalogues.md#standalone-linux-runtimes)
covers these choices, custom runtime builds and cache behavior.
Explicit `target_toolchain_roots` take precedence. On Apple Silicon,
automatic selection pairs hermetic LLVM 23.1.8.1 with the verified Darwin
compiler-rt and libLTO package. libc++ and libSystem come from the Apple SDK.

Hermetic LLVM zstd archives work with the tested Bazel 8/9 versions. Official
LLVM archives retain the Bazel-version-dependent compression selection described
above.

For complete control over the archive selected for each execution platform,
use the lower-level `urls`, `sha256`, and `strip_prefix` attributes instead.

The following module-extension snippet shows how to add an archive for a specific host before
the version was added to the bundled distribution data under
[`toolchain/distributions/`](toolchain/distributions).

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "19.1.6",
    sha256 = {"linux-x86_64": "d55dcbb309de7ade4e3073ec3ac3fac4d3ff236d54df3c4de04464fe68bec531"},
    strip_prefix = {
        "linux-x86_64": "LLVM-19.1.6-Linux-X64",
    },
    urls = {
        "linux-x86_64": [
            "https://github.com/llvm/llvm-project/releases/download/llvmorg-19.1.6/LLVM-19.1.6-Linux-X64.tar.xz",
        ],
    },
)
```

A majority of the complexity of this project is to make it generic for multiple
use cases. For one-off experiments with new architectures, cross-compilations,
new compiler features, etc., my advice would be to look at the toolchain
configurations generated by this repo, and copy-paste/edit to make your own in
any package in your own workspace.

```sh
bazel query --output=build @llvm_toolchain//:all | grep -v -e '^#' -e '^  generator'
```

Besides defining your toolchain in your package BUILD file, and until this
[issue](https://github.com/bazelbuild/bazel/issues/7746) is resolved, you would
also need a way for bazel to access the tools in LLVM distribution as relative
paths from your package without using `..` up-references. For this, you can
create a symlink that uses up-references to point to the LLVM distribution
directory, and also create a wrapper script for clang such that the actual
clang invocation is not through the symlinked path. See the files in the
`@llvm_toolchain//:` package as a reference.

```sh
# See generated files for reference.
ls -lR "$(bazel info output_base)/external/llvm_toolchain"

# Create symlink to LLVM distribution.
cd _your_package_directory_
ln -s ../....../external/llvm_toolchain_llvm llvm

# Create CC wrapper script.
mkdir bin
cp "$(bazel info output_base)/external/llvm_toolchain/bin/cc_wrapper.sh" bin/cc_wrapper.sh
vim bin/cc_wrapper.sh # Review to ensure relative paths, etc. are good.
```

See [bazel
tutorial](https://docs.bazel.build/versions/main/tutorial/cc-toolchain-config.html)
for how CC toolchains work in general.

### Query available LLVM versions

To list compiler versions for a dependency update bot, add this repository to
`MODULE.bazel` alongside the `toolchains_llvm` dependency:

```starlark
llvm_versions = use_repo_rule("@toolchains_llvm//toolchain:versions.bzl", "llvm_versions")
llvm_versions(name = "available_llvm")
```

On Linux and macOS, `bazel run @available_llvm//:list` prints a JSON array of
version strings in ascending order. The launcher requires `/bin/sh`. Bazel
targets can read `@available_llvm//:versions.json` directly without the
launcher. The query uses the pinned catalogue and does not download a compiler.

The list follows automatic archive selection for the execution host and Bazel
version. It includes one entry per unambiguous compiler release, omitting
package revisions and, by default, prereleases. It can be empty. To match a
custom selection, pass the same `exec_os`, `exec_arch`,
`use_builtin_llvm_distributions`, `extra_llvm_distribution_files`,
`extra_llvm_distributions` and `llvm_version_allow_prereleases` settings as
your toolchain. Explicit URLs, local installations and target runtime
requirements are outside this catalogue query.

### Requirements

Expression-based selectors and the independent prerelease controls below are
available starting with toolchains_llvm 1.13.0. Basic `first` / `latest`
comparisons were introduced in 1.6.0; see the [changelog](CHANGELOG.md) for
earlier feature availability.

Version requirements preserve reproducibility: selection uses a pinned catalogue,
not live upstream releases. They let projects bind automatic LLVM upgrades to
deliberate `toolchains_llvm` release upgrades. A `toolchains_llvm` release can add
new LLVM release identifiers to its checksummed catalogue. Upgrading the pinned
module then makes those releases eligible without a separate edit to an exact
`llvm_version`. Requirements restrict which of those additions a project will
adopt, for example by keeping LLVM within major version 23:

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "latest:major==23",
)
```

With this policy, upgrading `toolchains_llvm` to a release that adds a newer stable LLVM 23
version also upgrades the selected compiler, when an archive is available for the execution host.
Even a module release that only adds LLVM release identifiers can therefore update LLVM as part
of the same dependency upgrade. Adding LLVM 24 to the catalogue leaves this selection within
LLVM 23; adopting LLVM 24 requires an explicit selector change. Bare `latest` permits major
upgrades introduced by module upgrades as well. Exact versions remain useful when an LLVM
release must match another artifact, such as an instrumented libc++ build.

Selection uses the catalogue bundled with the pinned `toolchains_llvm` module plus explicitly
configured extra distributions. Builds do not query upstream for newly published LLVM releases.
With the same module, configured catalogue and execution host, the selected release stays the
same. A module upgrade or an explicit catalogue change is what makes additional releases eligible.

Version attributes accept exact versions or selectors of the form `first`, `first:<conditions>`,
`latest`, or `latest:<conditions>`. `latest` picks the newest matching release available for the
execution host; `first` picks the oldest. The same clause syntax applies to LLVM and catalogued
linker versions, and lets one configuration accommodate hosts whose available archives differ.

Conditions are comma-separated and combined with AND. toolchains_llvm supplies `major`, `minor`,
and `patch` as numeric release-component constants, so `latest:major==23,minor>=2` stays within
LLVM 23 and requires a minor version of at least 2. Comparisons and function expressions use
[mboworks_bzl's SemVer mode](https://mboworks.github.io/bzl/site/tag/0.8.0/docs/versions.html#semver).

<!-- prettier-ignore -->
| Selector                    | Selection policy                               |
| --------------------------- | ---------------------------------------------- |
| `latest:major==23`          | Newest stable LLVM 23 release for the host     |
| `latest:major==23,minor==1` | Newest stable 23.1 release for the host        |
| `latest:~=23.1.0,!=23.1.2`  | Newest stable compatible release except 23.1.2 |
| `first:>=22,<23`            | Oldest stable LLVM 22 release for the host     |

For all comparison operators, wildcard matching and compatible-release boundaries, see
[Compatible and matching requirements](https://mboworks.github.io/bzl/site/tag/0.8.0/docs/versions.html#compatible-and-matching-requirements).
Function clauses such as `major()==23` and more advanced inspection are documented under
[Requirement expressions and constants](https://mboworks.github.io/bzl/site/tag/0.8.0/docs/versions.html#requirement-expressions-and-constants).

`llvm_version_allow_prereleases` and `linker_version_allow_prereleases` each
default to `False`. They independently control bare and constrained
`first`/`latest` selectors for LLVM and catalogued linkers, respectively.
The flag controls whether prereleases are eligible; the requirements control
which versions qualify. Constraints do not need to name an RC, and naming
one does not by itself enable prereleases. Requirements and host availability
always apply. Exact version pins are unaffected.

```starlark
llvm.toolchain(
    name = "llvm_rc",
    llvm_version = "latest:>23.0,<=23.1",
    llvm_version_allow_prereleases = True,
)
```

This selects the newest matching LLVM 23.1.0 release candidate, then the final
23.1.0 release once its archive is in the configured catalogue for the execution
host. The bound `<=23.1` means `<=23.1.0`, not all 23.1.x patches.
See the migration guide for [other RC upgrade policies](docs/migration-1.13.0.md#choose-the-scope-of-rc-upgrades)
and [SemVer RC ordering](docs/migration-1.13.0.md#check-rc-ordering-under-semver),
including the difference between `rc10` and `rc.10`.

Linker selectors use the same bzl SemVer comparisons, requirement expressions,
projection constants, and first/latest selection as LLVM. For example:

```starlark
llvm.toolchain(
    name = "llvm_with_mold_rc",
    llvm_version = "latest:major==23",
    llvm_version_allow_prereleases = False,
    linker = {"": "mold"},
    linker_version = "latest:major==3,is_prerelease()==True",
    linker_version_allow_prereleases = True,
)
```

This selects stable LLVM and a mold prerelease independently. A matching mold
prerelease must exist in the configured linker catalogue (for example, through
`extra_linker_distribution_files`); selection does not discover live releases.
Linker candidates are restricted to the execution platform before version selection,
just as LLVM candidates are restricted to compatible archives. An exact
`linker_version = "3.0.0-rc1"` does not require enabling prereleases. Bare `mold`
without a version derives an exact pin from the injected mold module. The linker
flag has no effect on bundled linkers, `auto`, or absolute executable paths.
Both flags also work in feature overrides; changing only the linker flag can
reuse the base LLVM archive.

It is further possible to provide the version or requirement from an environment
variable with a fallback version or requirement. This works for both LLVM and
linker versions, for example `linker_version = "getenv(MOLD_VERSION,latest:major==3)"`
with `--repo_env=MOLD_VERSION=3.0.0`. Set the same variable named in `getenv`
through Bazel's `--repo_env=NAME=value`; for LLVM examples below, use
`--repo_env=LLVM_VERSION=version_or_requirement`. This makes the selected input
explicit. Environment-based selection is useful for integration or batch
testing across multiple LLVM or linker versions.

- `getenv(ENVIRONMENT_VARIABLE_NAME,fallback)`

Example `MODULE.bazel` (replace `llvm_version` with `llvm_versions`):

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_versions = {
        "": "getenv(LLVM_VERSION,latest:>=17.0.0,<20)",
        "darwin-x86_64": "15.0.7",  # Verify this works as opposed to using one version.
    },
)
```

In this example, MacOS x86 machines have their LLVM version hard-coded to
`15.0.7`. For all other targets the LLVM version is read from the environment
variable `LLVM_VERSION` which must be referenced on the Bazel command line as
explained above. If the variable is not present, then the LLVM version defaults
to the requirement expression `latest:>=17.0.0,<20`.

### Selecting Toolchains

If toolchains are registered (see Quickstart section above), you do not need to
do anything special for bazel to find the toolchain. You may want to check once
with the `--toolchain_resolution_debug` flag to see which toolchains were
selected by bazel for your target platform.

For specifying unregistered toolchains on the command line, please use the
`--extra_toolchains` flag. For example,
`--extra_toolchains=@llvm_toolchain//:cc-toolchain-x86_64-linux`.

### Restricting configuration to selected platforms

Use `supported_platforms` when a shared build configuration should configure LLVM
only on selected platforms, allowing other hosts to use another C++ toolchain:

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.5",
    supported_platforms = ["linux", "darwin-aarch64"],
)
use_repo(llvm, "llvm_toolchain")
register_toolchains("@llvm_toolchain//:all")
```

Here, `linux` matches any Linux architecture, while `darwin-aarch64` matches only
Apple Silicon Macs. `linux` and `darwin` are explicit OS-wide values, not string
prefixes. Other entries must be exact supported OS/architecture keys, such as
`linux-x86_64` or `darwin-aarch64` (use `aarch64`, not `arm64`, in this list).
Values such as `lin`, `linux-*`, and `ubuntu-22.04-x86_64` are invalid.
Matching uses the host OS and architecture unless overridden by `exec_os` and
`exec_arch`; it does not restrict cross-compilation targets.
An omitted or empty list preserves normal platform validation, including errors
for unknown operating systems. Excluded hosts skip compiler and runtime
selection, including with `hermetic` and `prefer-hermetic`. Included hosts
still require a matching version and an available LLVM distribution.

On excluded platforms, that configuration contributes no LLVM toolchain. Bazel
may select another registered C++ toolchain, often the system compiler, which
does not inherit the configured LLVM version or options. Resolution fails if no
compatible toolchain is available. Register `@llvm_toolchain//:all` rather than
specific toolchain labels, which will not exist on excluded platforms.

### Feature-based toolchain overrides

Keep one toolchain name and use its ordinary configuration as the fallback.
Conditional overrides can change any public `llvm_toolchain` setting, including
the LLVM distribution, linker, sysroot, flags, libraries and sandbox inputs:

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.2",
    linker = {"linux-x86_64": "mold", "darwin-aarch64": "auto"},
    linker_version = "latest",
)
llvm.feature_override(
    name = "llvm_toolchain",
    features = ["thin_lto", "-msan"],
    linker = {"linux-x86_64": ""},  # Use bundled LLD for LTO, retaining Darwin's auto.
)
llvm.feature_override(
    name = "llvm_toolchain",
    features = ["msan"],
    targets = ["linux-x86_64"],
    llvm_version = "22.1.8",
    libcxx_url = "https://github.com/RealtimeRoboticsGroup/toolchains/releases/download/22.1.8/libcxx-msan-22.1.8-x86_64-linux-gnu-ubuntu-22.04.tar.zst",
    libcxx_sha256 = "fd1ac49eeda4edc6deeda2037998e558718a63a5054fff4fdace7751b270217a",
    linker = {"linux-x86_64": ""},
)
use_repo(llvm, "llvm_toolchain")
register_toolchains("@llvm_toolchain//:all")
```

Different build configurations can already select different LLVM versions: this
example uses LLVM 23 normally, but LLVM 22.1.8 with its matching instrumented
libc++ for Linux x86-64 MSan builds (`--features=msan`). It needs no external roots
or root resets. The third-party instrumented libc++ is needed only for MSan; see
[MemorySanitizer](#memorysanitizer-and-the-instrumented-libc) for its requirements.

Use Bazel's signed feature notation: `features = ["thin_lto", "-msan"]` requires
`thin_lto` to be enabled and `msan` to be absent or disabled. All entries must
match; contradictory entries such as `["msan", "-msan"]` are rejected.
Unmentioned features are ignored. Names are arbitrary, not a hardcoded list.
Optional `targets` restricts an override to target OS/architecture keys. No match
uses the fallback unchanged; multiple matches fail with an ambiguity error.
Overrides do not stack or have implicit precedence.

Unspecified settings inherit from the fallback. Dictionaries merge by key;
each supplied value replaces the inherited value (lists are not appended).
Use `reset = ["attribute_name"]` to clear an inherited attribute before applying
the override. This also restores schema defaults, including empty values and
booleans that module-extension tags cannot distinguish from omitted arguments.
A scalar `llvm_version` or `linker_version` replaces its inherited plural map,
and vice versa.

#### Distribution overrides and inherited roots

`toolchain_roots` select an existing compiler installation instead of downloading
LLVM; `target_toolchain_roots` select its target headers and runtime libraries.
These are optional: the download-based MSan example above works without them.
If the fallback does have caller-provided roots (including `llvm.toolchain_root`
and `llvm.target_toolchain_root` tags), keeping them when selecting another LLVM
could ignore the requested compiler or mix it with the wrong standard library.

An override that explicitly supplies an LLVM download/selection setting, such as
`llvm_version`, `urls`, or `extra_llvm_distribution_files`, automatically discards
**both inherited root maps**, across all their platform entries. This also applies
when the supplied setting equals the fallback's value, or when a download/selection
setting appears in `reset`. No root `reset` is needed.

| Override contents                                        | Compiler and target roots                                                                                      |
| -------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------- |
| LLVM download/selection settings, without explicit roots | Use the override's selected distribution for the compiler and LLVM-provided target files.                      |
| LLVM download/selection settings, with explicit roots    | Use those explicit root maps in place of the inherited maps; roots not supplied use the selected distribution. |
| Only linker, flags or other toolchain configuration      | Retain the fallback's roots.                                                                                   |
| Only root maps, without LLVM download/selection settings | Merge root maps by platform key, like other dictionary settings; use `reset` if replacement is intended.       |

Thus the MSan override above also works with externally supplied LLVM 23 roots:
it uses LLVM 22.1.8's compiler and instrumented libc++, not those inherited roots.
The linker-only `thin_lto` override keeps them. Changing only `exec_os`, `exec_arch`
or `supported_platforms` also does not discard roots.

This changes where LLVM files come from, not the standard-library policy:
`stdlib` settings still apply, and macOS continues to use the Apple SDK's libc++.

The OS **sysroot is independent** of the LLVM distribution: an SDK or Linux sysroot
supplies OS headers and libraries, not the compiler installation. It remains
inherited even when both LLVM root maps are discarded. Supply `sysroot` in the
override to change particular platform entries, or use `reset = ["sysroot"]` to
clear the inherited map. Distribution selection does not fetch a new OS sysroot
or establish that the inherited one is compatible.

Selection happens during toolchain resolution from the build configuration's
`--features` (and `--host_features` for build tools), not from per-rule features,
implied C++ features, or compiler flags such as `-flto=thin`. Pass multiple
features with repeated `--features` options. Generated variants keep all toolchain
inputs consistent; registration may fetch distributions used by multiple variants.
Convenience targets such as `@llvm_toolchain//:clang-format` retain the fallback's
distribution.

### Bring Your Own LLVM

The following mechanisms are available for using an LLVM toolchain:

1. Host OS information is used to find the right pre-built binary distribution
   from llvm.org, given the `llvm_version` or `llvm_versions` attribute. The
   LLVM toolchain archive is downloaded and extracted as a separate repository
   with the suffix `_llvm`. The detection logic for `llvm_version` is not
   perfect, so you may have to use `llvm_versions` for some host OS type and
   versions. We expect the detection logic to grow through community
   contributions. We welcome PRs.
2. You can use the `urls` attribute to specify your own URLs for each OS type,
   version and architecture. For example, you can specify a different URL for
   Arch Linux and a different one for Ubuntu. Just as with the option above,
   the archive is downloaded and extracted as a separate repository with the
   suffix `_llvm`.
3. You can also specify your own bazel package paths or local absolute paths
   for each host os-arch pair through `llvm.toolchain_root` extension tags. Note
   that the keys here are different and less granular than the keys in the `urls`
   attribute. When using a bazel package path, each of the values is typically
   a package in the user's module or a repository declared with `use_repo_rule`
   (`local_repository` or `http_archive`); the BUILD file should be similar to
   `@toolchains_llvm//toolchain:BUILD.llvm_repo`. If using only
   `http_archive`, maybe consider using the `urls` attribute instead to get more
   flexibility if you need.
4. All the above options rely on host OS information, and are not suited for
   docker based sandboxed builds or remote execution builds. Such builds will
   need a single distribution version specified through the `distribution`
   attribute, or URLs specified through the `urls` attribute with an empty key, or
   a `llvm.toolchain_root` tag with an empty `targets` list.

### Sysroots

A sysroot can be specified through the `llvm.sysroot` module extension tag.
This can be either a path on
the user's system, or a bazel `filegroup` like label. One way to create a
sysroot is to use `docker export` to get a single archive of the entire
filesystem for the image you want. Another way is to use the build scripts
provided by the [Chromium
project](https://chromium.googlesource.com/chromium/src/+/HEAD/docs/linux/sysroot.md).

#### Sysroot inputs and the Bazel 8 action cache

The [sysroot archive rule](toolchain/sysroot.bzl) normally declares the
extracted tree as one directory. Bazel can stage it with a single symlink
and reuse its Merkle tree. With a disk or remote cache, Bazel 8 may look up
compile actions again after a server restart even when the headers have
not changed. If you see this in the build summary, try `use_file_glob = True`
on the archive rule:

```starlark
sysroot = use_repo_rule("@toolchains_llvm//toolchain:sysroot.bzl", "sysroot")
sysroot(
    name = "linux_sysroot",
    urls = ["https://commondatastorage.googleapis.com/chrome-linux-sysroot/toolchain/2202c161310ffde63729f29d27fe7bb24a0bc540/debian_stretch_arm64_sysroot.tar.xz"],
    sha256 = "e39b700d8858d18868544c8c84922f6adfa8419f3f42471b92024ba38eff7aca",
    use_file_glob = True,
)
llvm.sysroot(
    name = "llvm_toolchain",
    label = "@linux_sysroot//sysroot",
    targets = ["linux-aarch64"],
)
```

The label stays the same. The filegroup now contains individual files, which
costs more analysis and sandbox setup for large trees. Bazel globs stop at
nested packages and do not preserve empty directories. Check that the archive
has no nested BUILD files or problematic symlinks before enabling this mode.
To compare the two modes, build the same target twice with the same cache
settings and run `bazel shutdown` between builds. Compare the action cache and
disk or remote cache hit counts on the second build.

#### GNU glibc from separate packages

To supply GNU glibc without building a sysroot archive, use
[`glibc_sysroot`](toolchain/glibc.bzl) in `MODULE.bazel`. It downloads
checksum-pinned Debian 12 packages for the target and extracts their data
without installing packages or running maintainer scripts. The default set
includes glibc 2.36 runtime and development files, the dynamic loader,
Linux headers, libgcc and libstdc++.

```starlark
glibc_sysroot = use_repo_rule("@toolchains_llvm//toolchain:glibc.bzl", "glibc_sysroot")
glibc_sysroot(name = "glibc_x86_64", arch = "x86_64")

llvm.sysroot(
    name = "llvm_toolchain",
    label = "@glibc_x86_64//sysroot",
    targets = ["linux-x86_64"],
)
```

Use `arch = "aarch64"` and `targets = ["linux-aarch64"]` for ARM64. To
provide your own packages, pass `packages` to `glibc_sysroot` as a dictionary
mapping each Debian `.deb` URL to its SHA-256. This replaces the full
default set. Supply matching `libc6` and `libc6-dev` packages plus the
headers and compiler support packages your toolchain needs. The rule
expects Debian multiarch paths. Programs using newer glibc symbols need
a compatible glibc on the deployment system.

This works independently of the LLVM libc overlay. The
[example module](tests/MODULE.bazel) configures both architectures with
the same system libraries for overlay and glibc-only builds.

### LLVM libc overlay on Linux

[LLVM libc overlay mode](https://libc.llvm.org/overlay_mode.html) lets an
executable or shared library use LLVM implementations of functions such as
`strlen` and `round` while retaining the system C headers and falling back to
the system libc for functions such as `fopen`. Supply a target-compatible
`libllvmlibc.a` from an overlay build. The ordinary LLVM download does not
need to contain this archive.

For example, export the archive from `vendor/BUILD.bazel` with
`exports_files(["libllvmlibc.a"])` and add this tag next to your existing
`llvm.toolchain` declaration in `MODULE.bazel`:

```starlark
llvm.libc_overlay(
    name = "llvm_toolchain",
    label = "//vendor:libllvmlibc.a",
    targets = ["linux-x86_64"],
)
```

Use a separate tag with the matching archive for `linux-aarch64`. The label
must provide a single file. Bazel stages it for linking and places it after
the object files and before the toolchain's `-lm` and Clang's implicit libc.
Avoid adding an earlier `-lm` or `-lc` yourself. The overlay does not replace
calls optimized away by the compiler or references already resolved by
another library. It leaves the C++ standard library and sysroot selection
unchanged and requires a system libc, so `stdlib = "none"` is unsupported.

The [cross-compilation tests](tests/libc_overlay) use archives from Debian
and check both the linked symbols and the running programs.

### Cross-compilation

For an experimental, opt-in macOS arm64 SDK and Darwin-on-Linux execution example,
see [Darwin cross-compilation and execution](docs/darwin-linux.md). It combines
this toolchain with `apple-sdk-gen` and `rules_kido`; neither is required for
ordinary LLVM use. A generated SDK and a reduced Darwin guest do not replace
Xcode, Apple's linker, or native validation of all Apple platform features.

The toolchain supports cross-compilation if you bring your own sysroot. Linux
cross-compilation defaults to libstdc++ from the sysroot unless a separate
target runtime root supplies the requested library. Darwin targets use SDK
libc++; the execution host's standard library is not used for the target.
The following pairs have been tested to work for some hello-world binaries:

- {linux, x86_64} -> {linux, aarch64}
- {linux, aarch64} -> {linux, x86_64}
- {darwin, x86_64} -> {linux, x86_64}
- {darwin, x86_64} -> {linux, aarch64}

A recommended approach would be to define two toolchains, one without sysroot
for single-platform builds, and one with sysroot for cross-compilation builds.
Then, when cross-compiling, explicitly specify the toolchain with the sysroot
and the target platform. For example, see the [MODULE.bazel](tests/MODULE.bazel)
file for `llvm_toolchain_with_sysroot` and the [test
script](tests/scripts/run_xcompile_tests.sh) for cross-compilation.

```sh
bazel build \
  --platforms=@toolchains_llvm//platforms:linux-x86_64 \
  --extra_toolchains=@llvm_toolchain_with_sysroot//:cc-toolchain-x86_64-linux \
  //...
```

#### Per-target toolchain root

By default a single LLVM distribution (the "toolchain root") provides both the
clang/lld binaries that run (the _exec_ configuration) and the libraries that
get linked into the produced binaries (the _target_ configuration). When the
target needs a different distribution than the exec tools (for example a
target-arch build of libc++ or compiler-rt), specify it separately through the
`llvm.target_toolchain_root` module extension tag. It is the
per-target counterpart of `toolchain_roots` / `toolchain_root`, and falls back
to the exec toolchain root when unset.

Specify exactly one of `label` (a package containing the runtime distribution)
and `path` (an absolute installation path), scoped with `targets` when needed.
The target-root `path` form requires toolchains_llvm **2.0.0**; on 1.x, use the
`label` form for target roots.
Absolute target roots require an absolute execution root as well:

```starlark
llvm.toolchain_root(name = "llvm_toolchain", path = "/opt/llvm")
llvm.target_toolchain_root(
    name = "llvm_toolchain",
    targets = ["linux-aarch64"],
    path = "/opt/llvm-aarch64",
)
```

#### libc++ ABI v2 on Linux

The [unstable libc++ ABI](https://libcxx.llvm.org/DesignDocs/ABIVersioning.html)
is selected **when building libc++**. The generated configuration header,
library symbols and data layouts must agree. With LLVM 23, ABI v2 includes
the [size-based vector layout](https://libcxx.llvm.org/ABIGuarantees.html#libcpp-abi-vector-layout-size-based).
Adding a compiler define to a consumer cannot switch the prebuilt library.

From a checkout of this repository on Linux x86-64, run the
[packaging script](utils/build_libcxx_abi2.sh) with a native LLVM 23.1.5
distribution containing Clang and compiler-rt. It needs CMake, a build tool
such as Make, a working host C++ development environment, curl, GNU tar,
xz and GNU coreutils. It downloads the checksum-pinned LLVM source release,
builds static libc++, libc++abi and libunwind together with
`-DLIBCXX_ABI_VERSION=2`, and bundles their headers and libraries with
the compiler's resource directory.

```sh
utils/build_libcxx_abi2.sh /opt/llvm-23.1.5 libcxx-abi2-linux-x86_64.tar.gz &&
  runtime="$(mktemp -d "$HOME/llvm-abi2.XXXXXXXX")" &&
  tar -xzf libcxx-abi2-linux-x86_64.tar.gz -C "$runtime" &&
  printf 'Runtime root: %s\n' "$runtime"
```

Use the printed absolute path in your root `MODULE.bazel`. Always extract
into a fresh directory so old target-specific headers or libraries cannot
take precedence over the new package.

```starlark
local_repository = use_repo_rule("@bazel_tools//tools/build_defs/repo:local.bzl", "local_repository")
local_repository(name = "abi2_runtime", path = "/path/to/extracted/runtime")

llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(name = "llvm_abi2", llvm_version = "23.1.5")
llvm.target_toolchain_root(
    name = "llvm_abi2",
    label = "@abi2_runtime//:BUILD.bazel",
    targets = ["linux-x86_64"],
)
use_repo(llvm, "llvm_abi2")
register_toolchains("@llvm_abi2//:all")
```

For shared builds, publish the archive and use `http_archive` with the
printed SHA-256 in place of `local_repository`. Keep the default
`builtin-libc++` and rebuild C++ dependencies that exchange library types
across binary boundaries. Pin the runtime and compiler together across
upgrades. ABI v2 can change between LLVM releases. The example targets
ordinary Linux builds. MSan requires its own instrumented runtime, and
native macOS uses the Apple SDK's libc++.

The [integration test](tests/libcxx_abi2) checks the selected ABI, vector
layout, exception handling and linking against the v2 standard library.

#### Target triple

Each target OS/arch pair compiles for a fixed target triple, for example
`x86_64-unknown-linux-gnu` for `linux-x86_64`. Override it with the
`target_system_name` attribute, keyed by target OS/arch pair. The triple is
passed to clang as `--target`, names the target's libc++ directories
(`include/<triple>/c++/v1` and `lib/<triple>`), and is the toolchain's
`target_gnu_system_name`.

Linux overrides use `arch-vendor-linux-environment[-elf]`; include the vendor
(`unknown` is fine), even when a shorter spelling would be accepted by Clang.
The architecture must match the configured target pair. The environment must
be a [recognized GNU or musl ABI](toolchain/internal/target_triples.bzl), such as `gnu`, `gnueabihf`, `musl`,
`musleabi`, or `musleabihf`; arbitrary suffixes are rejected. The environment,
not the vendor or optional `elf` suffix, determines whether `target_libc`
reports `glibc` or `musl`. These triples do not specify a minimum libc version;
that compatibility depends on the supplied sysroot and linked libraries.

Changing the triple does not select a different LLVM archive, download a
sysroot, or build any runtimes. The execution compiler must still run on the
execution platform. For the default `builtin-libc++` configuration targeting
musl, supply a musl sysroot and a separate `target_toolchain_root` with
compatible libc++, libc++abi, libunwind and compiler-rt. The usual GNU/Linux
LLVM archives do not provide this musl stack.
For example, after defining `@llvm_runtimes_musl` and `@musl_sysroot`:

```starlark
llvm.toolchain(
    name = "llvm_toolchain_musl",
    llvm_version = "20.1.8",
    target_system_name = {"linux-x86_64": "x86_64-unknown-linux-musl"},
)
llvm.target_toolchain_root(
    name = "llvm_toolchain_musl",
    label = "@llvm_runtimes_musl//:BUILD.bazel",
    targets = ["linux-x86_64"],
)
llvm.sysroot(
    name = "llvm_toolchain_musl",
    label = "@musl_sysroot//:sysroot",
    targets = ["linux-x86_64"],
)
use_repo(llvm, "llvm_toolchain_musl")
register_toolchains("@llvm_toolchain_musl//:all")
```

The target runtime repository must expose the same header/library filegroups
as an LLVM distribution (see [the BUILD template](toolchain/BUILD.llvm_repo.tpl)),
including `extra_config_site`. Common libc++ headers live in `include/c++/v1`,
target-specific headers in `include/<triple>/c++/v1`, and libraries in
`lib/<triple>` or `lib`. Target-specific include and library paths take
precedence over generic paths. Clang's resource headers and target compiler-rt
libraries must be available under `lib/clang/<resource-version>` as well.

A separate target runtime root keeps the default `builtin-libc++` selection
when cross-compiling; it does not silently switch to libstdc++. Without a
separate root, including when `target_toolchain_roots` repeats the execution
root, the existing cross-compilation fallback to libstdc++ remains. For a
cross-target build, add matching triple, runtime-root, and sysroot entries for
that target pair. The [musl integration test](tests/musl)
demonstrates separate x86_64 and aarch64 runtimes, including C++ exceptions.

The musl toolchain matches the same platforms as a glibc one for the same pair,
so if you register both, tell them apart with a constraint of your own through
`extra_target_compatible_with`. Sysroot paths still use the pair's default
`multiarch` (for example `x86_64-linux-gnu`); set `multiarch` if a libstdc++
sysroot uses another tuple. The [sysroot path templates](#libstdc-and-yocto-sysroot-layouts)
continue to work: `{multiarch}` uses that override, while `{triple}` keeps its
documented built-in tuple, not the full `target_system_name`.
For libstdc++, supply its musl-built GCC/C++ runtime in the sysroot and select
the corresponding `stdlib` and layout settings below.

This is support for consuming supplied distributions and sysroots, not for
building the target runtime stack from source as hermetic-llvm does. Its
hermeticity remains dependent on the supplied artifacts and configuration;
setting a musl triple alone does not make the build fully hermetic.

#### libstdc++ and Yocto sysroot layouts

When linking against libstdc++ from a sysroot, three attributes (each keyed by
target OS/arch pair) tune how it is found and linked:

- `stdlib`: in addition to the values described under
  [Sysroots](#sysroots), `dynamic-stdc++` (optionally `dynamic-stdc++-<ver>`)
  behaves like `stdc++` but links `libstdc++.so` instead of the default static
  `libstdc++.a`.
- `multiarch`: overrides the multiarch tuple used to construct the sysroot
  include and library paths. Useful when the sysroot uses a non-standard tuple,
  e.g. Yocto's `aarch64-oe4t-linux`.
- `cxx_include_layout`: selects how libstdc++ headers and the gcc runtime libs
  are laid out in the sysroot. `debian` (the default) expects
  `/usr/include/<multiarch>/c++/<ver>` and `/usr/lib/gcc/<multiarch>/<ver>`;
  `yocto` expects `/usr/include/c++/<ver>/<multiarch>` and
  `/usr/lib/<multiarch>/<ver>`.
- `libstdcxx_include_dirs`, `gcc_lib_dirs` and `gcc_crt_dirs`: replace the
  layout's libstdc++ header directories, gcc runtime directories (`-L`) and
  crtbegin.o directories (`-B`) for sysroots that match neither. They are
  relative to the sysroot and may use `{version}`, `{multiarch}` and `{triple}`,
  the builtin tuple that `multiarch` does not change. A Buildroot
  sysroot, for example, keeps the gcc runtime under the plain triple:

  ```starlark
  llvm.toolchain(
      name = "llvm_buildroot",
      llvm_version = "23.1.5",
      gcc_lib_dirs = {"linux-aarch64": ["usr/lib/gcc/{triple}/{version}"]},
      libstdcxx_include_dirs = {"linux-aarch64": [
          "usr/include/c++/{version}",
          "usr/include/c++/{version}/{multiarch}",
          "usr/include/c++/{version}/backward",
      ]},
      multiarch = {"linux-aarch64": "aarch64-buildroot-linux-gnu"},
      stdlib = {"linux-aarch64": "dynamic-stdc++-14"},
  )
  ```

All of these are optional: omit them to get static libstdc++ linking, the
builtin multiarch tuple, and the `debian` layout.

### Multi-platform builds

The toolchain supports multi-platform builds through the combination of the
`exec_os`, `exec_arch` attribute pair, and either the `distribution` attribute,
or the `urls` attribute. This allows one to run their builds on one platform
(e.g. macOS) and their build actions to run on another (e.g. Linux), enabling
remote build execution (RBE). For example, see the [MODULE.bazel](tests/MODULE.bazel)
file for `llvm_toolchain_linux_exec` and the [test
script](tests/scripts/run_docker_exec_test.sh) for running the build actions on
Linux even if the build is being run from macOS.

```sh
bazel build \
  --platforms=@toolchains_llvm//platforms:linux-x86_64 \
  --extra_execution_platforms=@toolchains_llvm//platforms:linux-x86_64 \
  --extra_toolchains=@llvm_toolchain_linux_exec//:cc-toolchain-x86_64-linux \
  //...
```

### Supporting New Target Platforms

The following is a rough (untested) list of steps:

1. To help us detect if you are cross-compiling or not, note the arch string as
   given by `python3 -c 'import platform; print(platform.machine())`.
2. Edit `SUPPORTED_TARGETS` in
   [toolchain/internal/common.bzl](toolchain/internal/common.bzl) with the os
   and the arch string from above.
3. Add `target_system_name`, etc. in
   [toolchain/cc_toolchain_config.bzl](toolchain/cc_toolchain_config.bzl).
4. For cross-compiling, add a `platform` bazel type for your target platform in
   [platforms/BUILD.bazel](platforms/BUILD.bazel), and add an appropriate
   sysroot entry to your `llvm_toolchain` repository definition.
5. If not cross-compiling, bring your own LLVM (see section above) through the
   `toolchain_roots` or `urls` attribute.
6. Test your build.

### Sandbox

Sandboxing the toolchain introduces a significant overhead (100ms per action,
as of mid 2018). To overcome this, one can use
`--experimental_sandbox_base=/dev/shm`. However, not all environments might
have enough shared memory available to load all the files in memory. If this is
a concern, you may set the attribute for using absolute paths, which will
substitute templated paths to the toolchain as absolute paths. When running
bazel actions, these paths will be available from inside the sandbox as part of
the / read-only mount. Note that this will make your builds non-hermetic.

### Compatibility

The toolchain is tested to work with `rules_go`, `rules_rust`, and
`rules_foreign_cc`.

### Objective-C on macOS

`objc_library` from `rules_cc` can compile Objective-C (`.m`) and
Objective-C++ (`.mm`) with the same LLVM toolchain as your C and C++ targets.
Keep `register_toolchains("@llvm_toolchain//:all")` and provide a macOS SDK.
The [macOS test](tests/BUILD.bazel) links a C++ executable against an
`objc_library` that uses CoreBluetooth. Files in `srcs` use automatic reference
counting (ARC). Use `non_arc_srcs` for files that require manual memory management.

For builds that need the full
[Apple toolchain](https://github.com/bazelbuild/apple_support#toolchain-setup),
such as Apple application bundles, you can set `supported_platforms = ["linux"]`
on `llvm.toolchain` to leave native macOS builds to Apple Clang. The
[platform restriction](#restricting-configuration-to-selected-platforms)
applies to the execution host and affects C and C++ as well.

### Clang configuration files

To pass a [Clang configuration file](https://clang.llvm.org/docs/UsersManual.html#configuration-files)
to sandboxed actions, declare it as an input and pass its execution-root path
to the driver. For example, put `compile.cfg` and `link.cfg` next to your root
`BUILD.bazel` and add `exports_files(["compile.cfg", "link.cfg"])` to that file.
Add these settings to the Quickstart toolchain:

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.5",
    extra_compiler_files = "//:compile.cfg",
    extra_compile_flags = {"": ["--config=./compile.cfg"]},
    extra_linker_files = "//:link.cfg",
    extra_link_flags = {"": ["--config=./link.cfg"]},
)
```

Try `-DPROJECT_CONFIG=42` in `compile.cfg` and `-Wl,-v` in `link.cfg`.
The `./` makes Clang read an explicit path instead of searching configuration
directories. Declare any included files too, for example with a `filegroup`.
Ordinary config options precede command-line flags, so later flags can override
them. This example uses source files in the main module and assumes the Clang
driver supports `--config`.

### Code coverage

See [C++ code coverage with LLVM](docs/code-coverage.md) for a combined LCOV
report and a per-test HTML report with branch counts using `llvm-cov show`.

### Accessing tools

The LLVM distribution also provides several tools like `clang-format`. You can
depend on these tools directly in the bin directory of the distribution. When
not using the `toolchain_roots` attribute, the distribution is available in the
repo with the suffix `_llvm` appended to the name you used for the
`llvm_toolchain` rule. For example, `@llvm_toolchain_llvm//:bin/clang-format`
is a valid and visible target in the quickstart example above.

When using the `toolchain_roots` attribute, there is currently no single target
that you can reference, and you may have to alias the tools you want with a
`select` clause in your workspace.

As a convenience, some targets are aliased appropriately in the configuration
repo (as opposed to the LLVM distribution repo) for you to use and will work
even when using `toolchain_roots`. The complete list is in the file
[aliases.bzl](toolchain/aliases.bzl). If your repo is named `llvm_toolchain`,
then they can be referenced as:

- `@llvm_toolchain//:omp`
- `@llvm_toolchain//:clang-format`
- `@llvm_toolchain//:llvm-cov`

### Debugging with LLDB

The configuration repository exposes the execution distribution's `bin/lldb`
as `@llvm_toolchain//:lldb`. For a local debug build:

```sh
bazel run @llvm_toolchain//:lldb -- --version
bazel run -c dbg --run_under='@llvm_toolchain//:lldb --' //:hello
```

At the LLDB prompt, set a breakpoint with `breakpoint set --name main`
and enter `run`. Debugging requires the distribution's runtime libraries and
host support for launching a debugger. A distribution without LLDB still
works for ordinary C/C++ builds.

### clangd and compiler wrappers

A compilation database generated for this toolchain may name `cc_wrapper.sh`
as the compiler. To let clangd query that wrapper for its system include paths,
add its path to clangd's `--query-driver` option. Find the wrapper in the
compilation database and replace the placeholder below with its absolute path
after confirming it belongs to your trusted toolchain. For example, in VS Code's
clangd extension settings:

```json
"clangd.arguments": ["--query-driver=/absolute/path/to/trusted/cc_wrapper.sh"]
```

If you already allow other compiler drivers, include their patterns in the same
comma-separated option. clangd may execute matching drivers when processing a
compilation database, so allow only paths you trust. See [clangd's system headers documentation](https://clangd.llvm.org/guides/system-headers#query-driver)
for details.

### Linker selection

By default every generated toolchain uses the LLD linker bundled with its LLVM
distribution. The `linker` attribute can instead select the execution
platform's native linker or an explicit local linker path. Like other
per-target settings, it is a dictionary keyed by target OS and architecture;
the empty key applies to every target:

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.2",
    linker = {"darwin-aarch64": "auto"},
)
```

The accepted values are:

- An empty value (the default): use the linker included in the selected LLVM
  distribution. The `linker` attribute may simply be omitted for this behavior.
- `auto`: use the execution platform's native linker. On Darwin this is the
  linker selected by the active Xcode developer directory (`xcrun --find ld`);
  on Linux it is `ld` from `PATH`. Execution and target operating systems must
  match.
- Any other name: download a checksum-pinned executable with that name from the
  bundled linker catalogue. Its version comes from
  `linker_version`/`linker_versions`. As a convenience specific to version
  discovery, bare `mold` may instead derive its version from an injected mold
  module.
- An absolute path, such as `/usr/bin/ld`: use that executable directly.

Native and explicitly pathed linkers are local execution-platform dependencies.
The same path must exist on a remote executor, so bundled LLD is preferable for
hermetic or remote builds. An arbitrary local linker is conservatively treated
as not supporting Bazel's start/end-lib optimization.

The empty linker selection—not a special linker name—selects the linker included
in the configured LLVM archive. Consequently, `lld` is treated like every other
catalogue name and requires a matching catalogue entry and version.

#### Catalogued linkers

Any non-empty linker name other than `auto` is resolved through
[`linkers.jsonc`](toolchain/distributions/linkers.jsonc). The catalogue maps a
linker name and version to checksum-pinned binaries for each execution platform.
This mechanism is generic; mold is currently the first linker provided by the
built-in catalogue.

Projects can add or override catalogue entries without modifying
toolchains_llvm by passing JSON or JSONC labels through
`extra_linker_distribution_files`. Files are merged in order after the built-in
catalogue; a later entry replaces the same linker, version, and execution
platform. Set `use_builtin_linker_distributions = False` to use only the
provided files:

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.2",
    linker = {"": "company_linker"},
    linker_version = "latest:>=1.0.0,<2.0.0",
    extra_linker_distribution_files = ["//config:linkers.jsonc"],
)
```

Each catalogue entry supplies checksum-pinned artifacts by linker name, version,
and execution platform. Optional linker capabilities are declared in
`linker_features`; an omitted feature is treated conservatively as unsupported:

```jsonc
{
  "company_linker": {
    "1.2.3": {
      "linux-x86_64": {
        "urls": ["https://example.invalid/company-linker-1.2.3.tar.gz"],
        "sha256": "<sha256>",
        "strip_prefix": "company-linker-1.2.3",
        "binary": "bin/company-linker",
        "linker_features": ["start_end_lib"],
      },
    },
  },
}
```

`first`, `latest`, and constrained selections consider only versions that have
an artifact for the current execution platform.

[mold](https://github.com/rui314/mold) is available on Linux x86_64 and
AArch64, and on Apple Silicon Macs starting with
[mold 3.1.0](https://github.com/rui314/mold/releases/tag/v3.1.0). Upstream
marks Mach-O support as beta. The macOS archive runs on arm64 and can link
both arm64 and x86_64 Mach-O targets. Intel Macs have no prebuilt archive.
The toolchain invokes `ld64.mold` for Darwin targets and keeps the ELF driver
for Linux targets, including when cross-compiling from macOS.

Select mold explicitly and provide a version requirement using the same
syntax as `llvm_version`. This example uses mold only for macOS arm64 targets.
Use `linker = {"": "mold"}` to select it for all targets.

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.5",
    linker = {"darwin-aarch64": "mold"},
    linker_version = "3.1.0",
)
```

For per-target requirements use `linker_versions`, keyed like the `linker`
map. Setting both `linker_version` and `linker_versions` is an error.
`linker_version = "latest"` selects the newest mold release known to the
catalogue. To use an already installed mold instead of downloading one, provide
its absolute path, for example `linker = {"": "/usr/bin/mold"}` on Linux.
For Darwin targets, point to the installed `ld64.mold` executable. The `auto`
selection resolves the platform's native `ld`. It does not search for mold.
Version requirements apply only to catalogue selections. They are ignored for
`auto`, absolute paths, and the linker included in the LLVM distribution, so a
default `linker_version` can be combined with platform-specific overrides.

##### Optional mold module version inference

Depending on the mold Bazel module is entirely optional. It does not enable the
`mold` linker selection or provide the executable. Its only special role is to
supply the version when `linker = {"": "mold"}` is used without
`linker_version`.
Keeping that version in a standard `bazel_dep` allows dependency-management
tools such as Dependabot or Renovate to discover and update it. toolchains_llvm
reads the resolved module version and selects the corresponding catalogue
entry:

```starlark
bazel_dep(name = "mold", version = "2.40.4")

llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
inject_repo(llvm, "mold")
```

Bare `mold` then downloads the matching checksum-pinned official executable:

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.2",
    linker = {
        "linux-aarch64": "mold",
        "linux-x86_64": "mold",
    },
)
```

The bundled catalogue includes mold 3.1.0 and retains previously catalogued
versions. See [`linkers.jsonc`](toolchain/distributions/linkers.jsonc) for the
complete version list.

Module-based version selection does not bypass the catalogue. If dependency
management updates mold to a release that toolchains_llvm does not yet know,
repository configuration fails and reports the supported versions. The release
must first be added to `toolchain/distributions/linkers.jsonc` with the SHA-256
digests of its executor-specific artifacts. toolchains_llvm deliberately does
not synthesize a release URL and download it without a checksum: the predictable
asset naming scheme is not a substitute for artifact verification.

Catalogued executables are copied into the generated toolchain's declared linker
inputs, so sandboxed and remote actions receive them. A selected linker cannot
be built with the toolchain that is supposed to use it because that would create
a linker bootstrap cycle.

#### Native test links with mold (Linux)

Use `--features=test_link_mold` to select mold for `cc_test` executables.
This works with ordinary C and C++ compilation. Other targets keep their
configured linker.

```sh
bazel test --features=test_link_mold //:core_test
```

The test linker defaults to mold 3.1.0. Set `test_mold_version` on
`llvm.toolchain` to choose another catalogued version at least that recent.
Tests use the native code when objects also contain bitcode. Bazel's
`thin_lto` pipeline takes precedence when enabled.

#### Optional mold release links with LLVMgold (Linux)

[Selective FatLTO](#selective-fatlto-linux) uses bundled LLD by default.
To select mold for marked release links, supply a single-file label for a compatible
`LLVMgold.so` built for the execution platform and matching the compiler.
Neither the minimal archive nor mold supplies the plugin. If it needs shared
libraries, include them in the plugin target's runfiles so sandboxed and
remote links receive them with the plugin. This example assumes the plugin
can load the libraries from their paths in the plugin repository.

```starlark
filegroup(
    name = "plugin",
    srcs = ["LLVMgold.so"],
    data = [":runtime_libraries"],
    visibility = ["//visibility:public"],
)
```

Use the single-file target in your module.

```starlark
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.5",
    fat_lto_mold_version = "3.1.0",
    fat_lto_llvmgold = "@my_llvm_plugins//:plugin",
)
```

`fat_lto_mold_version` defaults to `3.1.0` and uses the
[linker catalogue](#catalogued-linkers) independently of `test_mold_version`
and `linker_version`.
Use mold 3.1.0 or newer. The plugin is passed only to marked release links.
Bazel shares linker inputs within each toolchain configuration. Enabling
the test linker makes its executable a declared input for that configuration.
Configuring LLVMgold and enabling fat objects also adds the release linker
and plugin to the inputs. Global ThinLTO, ASan, MSan or TSan requests skip
those release inputs. Only matching link actions invoke those tools.
With a custom catalogue, Bazel uses ordinary archives unless all selected
linkers advertise `start_end_lib`.

### C++ named modules

The toolchain supports Bazel's experimental C++ named-module pipeline. A
module interface declared with `cc_library.module_interfaces` is compiled to a
PCM, Bazel scans its module dependencies with LLVM's `clang-scan-deps`, and
dependent `cc_*` targets can import the module by name.

The currently tested configuration is Bazel 9.2 with LLVM 22 on Linux and
macOS. The selected LLVM distribution must contain `bin/clang-scan-deps`; this
is especially important for custom distributions described in
[Bring Your Own LLVM](#bring-your-own-llvm). Bazel 7 and 8 do not expose the
required `cc_library` module API. Windows is not currently tested.

Declare module interfaces separately from ordinary sources:

```starlark
cc_library(
    name = "geometry",
    module_interfaces = ["geometry.cppm"],
)

cc_binary(
    name = "app",
    srcs = ["app.cc"],
    deps = [":geometry"],
)
```

For example, `geometry.cppm` can export a module and `app.cc` can import it:

```cpp
// geometry.cppm
export module geometry;
export int area(int width, int height) { return width * height; }

// app.cc
import geometry;
```

Enable Bazel's experimental module support and the toolchain feature, and
select C++20 or newer:

```sh
bazel build //:app \
  --experimental_cpp_modules \
  --features=cpp_modules \
  --cxxopt=-std=c++20
```

The toolchain configures Bazel's module dependency-scanning action and emits
relocatable PCMs. It also embeds module inputs so compilation databases and
tools such as clang-tidy retain the source information they need. Without the
`cpp_modules` feature, the toolchain continues to disable C++ named modules to
preserve the existing Clang module-map behavior used by `layering_check`.

### libc++ standard library modules

With a [standalone Linux runtime](docs/distribution-catalogues.md#standalone-linux-runtimes)
and Bazel 9, add `@llvm_toolchain//:std` to the dependencies of a target
that uses `import std;`. For `import std.compat;`, use
`@llvm_toolchain//:std_compat`, which also depends on `std`.

```starlark
cc_binary(
    name = "app",
    srcs = ["app.cc"],
    features = ["cpp_modules", "-layering_check"],
    deps = ["@llvm_toolchain//:std_compat"],
)
```

```cpp
import std.compat;
int main() {
  const std::string greeting = "hello";
  ::puts(greeting.c_str());
}
```

Build with `--experimental_cpp_modules --cxxopt=-std=c++23`. Set the
features above on each module interface and importer so unrelated targets
can keep using Clang module maps for `layering_check`. Use the same ABI
settings for the modules and their consumers. For example, if a dependency
defines `_FILE_OFFSET_BITS=64`, pass `--copt=-D_FILE_OFFSET_BITS=64` to
ensure glibc declares the same types in every target.

Bazel builds the provided interfaces once per configuration. By default
the disk cache retains your compiled modules and skips the standard-library
module actions. Set `cache_libcxx_modules = True` on `llvm.toolchain` to
cache both. See [CI cache setup](docs/distribution-catalogues.md#cache-consumer-modules-separately).
The interfaces compile with `-U_FORTIFY_SOURCE` because glibc's fortified
printf overloads have internal linkage. Consumer compile flags are unchanged.

### Strict header deps (Linux only)

The toolchain supports Bazel's `layering_check` feature, which relies on
[Clang modules](https://clang.llvm.org/docs/Modules.html) to implement strict
deps (also known as "depend on what you use") for `cc_*` rules. This feature
can be enabled by enabling the `layering_check` feature on a per-target,
per-package or global basis.

### Preserve hot and cold code sections (Linux)

Set `features = ["preserve_text_sections"]` on a `cc_binary` or
`cc_shared_library` to pass `-z keep-text-section-prefix` to bundled LLD.
This preserves distinct output sections such as `.text.hot`,
`.text.unlikely` and `.text.split` when the compiler emits them.
The feature leaves test links and alternative linkers unchanged.

For profile-guided optimization, enable the feature on both the training
and profile-use builds. A training binary can have cold paths before a
profile exists. The measured profile can identify additional hot functions
and cold blocks. This option does not enable profiling or machine-function
splitting. To combine it with selective full LTO, set
`features = ["fat_lto_link", "preserve_text_sections"]` on release targets.

### Selective FatLTO (Linux)

Use [LLVM FatLTO](https://llvm.org/docs/FatLTO.html) to share C and C++
objects between native test links and optimized release links. For Linux ELF
targets with Clang and LLD 18 or newer, enable the same compilation feature
for both builds. Mark each release `cc_binary` or `cc_shared_library` with a
rule feature.

```starlark
cc_library(name = "core", srcs = ["core.cc"], linkstatic = True)
cc_test(name = "core_test", srcs = ["core_test.cc"], deps = [":core"])
cc_binary(
    name = "app",
    srcs = ["main.cc"],
    features = ["fat_lto_link"],
    deps = [":core"],
)
```

```sh
bazel test -c opt --features=fat_lto_objects //:core_test
bazel build -c opt --features=fat_lto_objects //:app
```

| Selection                     | Effect                                                                                                              |
| ----------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| `--features=fat_lto_objects`  | Compile with `-flto=full -ffat-lto-objects`. Each object contains machine code and an embedded `.llvm.lto` section. |
| `features = ["fat_lto_link"]` | With `fat_lto_objects` enabled, use full LTO on this final link. The default release linker is the bundled LLD.     |

The bundled LLD in minimal hermetic-LLVM supports this workflow directly.
Unmarked targets keep their configured linker. Both the `cc_test` executable
and the helper library built by `dynamic_link_test_srcs` link natively even
if they inherit the release marker. A `testonly` helper binary is still a
binary, so mark releases individually or opt helpers out with
`features = ["-fat_lto_link"]`.

The marker alone has no effect. Set `features = ["-fat_lto_objects"]` on a
test or test-only library to skip bitcode generation for its own sources.
Its dependencies still use their usual settings. Bazel's `thin_lto` takes
precedence. The `asan`, `msan` and `tsan` features suppress FatLTO to avoid
[duplicate instrumentation](https://github.com/llvm/llvm-project/issues/159629).

Keep compilation options, platforms and configurations consistent so Bazel
can reuse library objects. PIC and non-PIC objects remain separate. A final
link can optimize across its bitcode inputs, including static library members.
Already linked shared libraries retain their own optimization boundaries.
Fat objects cost additional compile time and storage.

### ThinLTO

Use `bazel build -c opt --features=thin_lto //...`. Linux uses Bazel's separate
ThinLTO indexing/backend actions; macOS uses linker-managed ThinLTO, passing
`-flto=thin` during compilation and linking. On macOS this is selected through
configuration-level `--features` (or `--host_features` for build tools), not
rule-local `features` attributes. LLVM 23 on macOS still needs the native linker
override described above.

### Sanitizers

The toolchain can build with AddressSanitizer, UndefinedBehaviorSanitizer,
ThreadSanitizer, or MemorySanitizer. Enable them via Bazel features; supported
combinations such as ASan+UBSan can be enabled together:

```sh
bazel build //... --features=asan
bazel build //... --features=ubsan
bazel build //... --features=tsan
bazel build //... --features=msan   # Linux only; see below
bazel build //... --features=asan --features=ubsan
```

`asan`, `ubsan`, and `tsan` are rules_cc's stock sanitizer features and work
with the regular standard library. Enabling sanitizers as features means Bazel
resets them to `--host_features` in the exec configuration, so build tools stay
uninstrumented. For finer-grained control, combine with
`--copt=-fsanitize-ignorelist=...` (the provided file is made available to
compile actions via the `extra_compiler_files` attribute).

MemorySanitizer additionally swaps in an instrumented libc++ (see below).

#### MemorySanitizer and the instrumented libc++

MemorySanitizer is Linux-only and is enabled with `--features=msan`. A feature
is used so Bazel resets it to `--host_features` in the exec configuration,
keeping build tools uninstrumented.

Requesting `--features=msan` on an unsupported target, including macOS, fails
with a fatal error instead of silently producing an uninstrumented build.

MemorySanitizer reports false positives unless the C++ standard library is also
instrumented, so `msan` swaps the toolchain's libc++ for an instrumented build
(headers under `libcxx-msan/include`, libraries under `libcxx-msan/lib`).
For matched prebuilt LLVM 22.1.8 and instrumented libc++ packages on Linux
x86_64/AArch64, use the opt-in
[`msan.jsonc`](toolchain/distributions/msan.jsonc) catalogue:

```starlark
llvm.feature_override(
    name = "llvm_toolchain",
    features = ["msan"],
    targets = ["linux-x86_64", "linux-aarch64"],
    llvm_version = "22.1.8",
    use_builtin_llvm_distributions = False,
    extra_llvm_distribution_files = [
        "@toolchains_llvm//toolchain/distributions:msan.jsonc",
    ],
    stdlib = {"linux-x86_64": "builtin-libc++", "linux-aarch64": "builtin-libc++"},
    linker = {"linux-x86_64": "", "linux-aarch64": ""},
)
```

The catalogue pins both compiler and runtime checksums, downloads the matching
`libcxx-msan` overlay automatically, and requires `--features=msan`. The default
toolchain remains unchanged for non-MSan builds and execution tools. Do not also
set `libcxx_url`/`libcxx_sha256` on this variant. See
[catalogue profiles](docs/distribution-catalogues.md#msan-specific-distributions)
for the package source, matching rules and limitations.

For cross-compilation, keep the target sysroot in the normal toolchain
configuration. The catalogue automatically selects the target's headers,
compiler-rt/builtins and instrumented libc++, while using the execution
platform's compiler and linker. No manual target runtime roots are needed.
The catalogue includes execution tools for Linux x86_64/AArch64 and macOS
AArch64; MSan targets remain Linux-only.

For a custom instrumented libc++, build it from matching LLVM sources and
point the distribution at it with the `libcxx_url`
and `libcxx_sha256` attributes (`llvm`/`llvm_toolchain` rules, or the
`llvm.toolchain` module extension tag):

```python
llvm(
    name = "llvm_toolchain_llvm",
    llvm_version = "20.1.0",
    libcxx_url = "https://example.com/libcxx-msan-20.1.0-x86_64-linux-gnu.tar.zst",
    libcxx_sha256 = "<sha256>",
)
```

Build the instrumented libc++ following the [MemorySanitizer libc++
how-to](https://github.com/google/sanitizers/wiki/MemorySanitizerLibcxxHowTo),
e.g.:

```sh
cmake -GNinja <llvm-src>/runtimes \
  -DCMAKE_BUILD_TYPE=Release \
  -DLLVM_ENABLE_RUNTIMES="libcxx;libcxxabi;libunwind" \
  -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ \
  -DLLVM_USE_SANITIZER=MemoryWithOrigins \
  -DLLVM_ENABLE_PIC=ON \
  -DCMAKE_INSTALL_PREFIX=<prefix>
ninja && ninja install
# Archive the resulting <prefix>/lib and <prefix>/include directories; that is
# the layout extracted into libcxx-msan/. libunwind itself is too low-level to
# instrument, so overwrite the instrumented libunwind.* with the uninstrumented
# one from your clang distribution before archiving.
```

## Distribution data and scripts

The list of LLVM releases this toolchain knows about lives as JSONC data
under [`toolchain/distributions/`](toolchain/distributions). A repository
rule merges the four default catalogues into a single lookup table:

| file                                                                 | role                                                                                                                                       |
| -------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| [`pre_github.jsonc`](toolchain/distributions/pre_github.jsonc)       | LLVM 6.x–9.x hosted on releases.llvm.org. Hand-maintained, frozen.                                                                         |
| [`github_legacy.jsonc`](toolchain/distributions/github_legacy.jsonc) | LLVM 10.x–18.x with pre-19.x irregular naming. Hand-maintained, frozen.                                                                    |
| [`github.jsonc`](toolchain/distributions/github.jsonc)               | LLVM 19.x and newer. Regenerated end-to-end by `utils/update_distributions.sh`.                                                            |
| [`extra.jsonc`](toolchain/distributions/extra.jsonc)                 | Empty by default. Downstream slot for additional bundled releases; loaded last, so any key here overrides the same key in the other files. |

The optional [`hermetic_llvm.jsonc`](toolchain/distributions/hermetic_llvm.jsonc)
and [`msan.jsonc`](toolchain/distributions/msan.jsonc) catalogues are loaded only
when selected through `extra_llvm_distribution_files`; see
[distribution catalogue profiles](docs/distribution-catalogues.md).

Each file has the shape:

```jsonc
{
  "_meta": {
    "description": "...",
    "base_url": {
      "": "https://example.com/llvm-{version}/",
      "<version>": "https://override/{version}/", // optional per-version
    },
  },
  "<tarball-basename>": "<sha256>",
  "<full-url-or-path>": "<sha256>",
}
```

`base_url` is optional. Its `""` key sets a per-file default URL template;
the optional `"<version>"` keys override individual releases. Templates may
contain `{version}` (substituted at materialization time) and should end
with `/` — the basename is appended directly. Files that omit `base_url`
fall back to the standard GitHub release URL
(`https://github.com/llvm/llvm-project/releases/download/llvmorg-{version}/`).

Entry keys are either a tarball **basename** (URL derived via `base_url`)
or a **full URL/path** (used verbatim, bypassing `base_url`). Comments are
stripped before parsing, and trailing commas are tolerated.

The distribution data and both helper scripts retain `.tar.zst`, `.tar.xz`,
and `.tar.gz` archives with their checksums. Automatic selection prefers zstd
on Bazel 9.3.0 and newer, with xz and gzip as fallbacks. Older Bazel versions
skip zstd because they cannot unpack LLVM 23's large-window archives. Archive
compatibility is decided by the toolchain selector, not the scripts.
Bazel 10 rolling releases support zstd from `10.0.0-pre.20261001.2`; earlier
rolling releases and Bazel 9.3.0 RCs retain the xz/gzip fallback.

### Two helper scripts

- **`utils/update_distributions.sh`** — invokes `utils/update_distributions.py`
  to refresh [`github.jsonc`](toolchain/distributions/github.jsonc) from LLVM
  releases, [`hermetic_llvm.jsonc`](toolchain/distributions/hermetic_llvm.jsonc)
  from stable hermetic-LLVM 23+ compiler packages, and
  [`linkers.jsonc`](toolchain/distributions/linkers.jsonc) from mold releases.
  Hermetic package revisions retain their complete release URLs; a changed
  checksum for an existing URL is an error. It refreshes the mold version in the Bazel Central Registry
  and the three newest stable mold releases, preserving previously catalogued
  versions, other linkers, and additional execution platforms. Catalogue
  removals require an explicit change; updates do not prune older entries.
  Use this when contributing new releases to the bundled lists.
  The script also regenerates the distribution test golden files so
  the diff stays self-contained. No tarballs are downloaded — checksums come
  from GitHub's release-asset `.digest` field, with existing values
  preserved for older assets that predate that field. Set `GITHUB_TOKEN` to
  avoid the unauthenticated API rate limit. See `-h` for details.
  To refresh independent feeds, repeat `--catalog`, for example
  `./utils/update_distributions.sh --catalog llvm --catalog mold` or
  `--catalog hermetic`. Unselected feeds are not contacted. All selected feeds
  are validated before any catalog is written; integrity failures are never
  ignored just to let an unrelated update proceed.

- **`utils/extra_distributions.sh`** — prints checksums for a single LLVM
  release, formatted to paste straight into the `extra_llvm_distributions`
  attribute shown earlier. Use this only when the version you want is _not
  yet bundled_ in `github.jsonc`; if it is, just bump `llvm_version` and let
  the toolchain pick up the existing entries. Falls back to downloading
  tarballs and computing SHA-256 locally for older assets that don't have a
  `.digest`. See `-h` for details.

The shell entry points run on Linux, macOS, and on Windows under Git Bash /
MSYS2 / WSL. The updater requires Python 3.9 or newer and `bazel` to regenerate
goldens; its shell wrapper additionally requires `bash`. It uses `gh` for
authentication when available and `GITHUB_TOKEN` is unset, and optionally uses
Trunk or the repository's Prettier launcher for formatting.
`utils/extra_distributions.sh` requires `bash`, `curl`, `jq`, `awk`, and either
`sha256sum` (Linux, Git Bash) or `shasum` (macOS).

## Compatibility and migration notes

### 2.0.0: Bzlmod-only installation

WORKSPACE installation and dependency bootstrap are removed. Use `MODULE.bazel`
and the LLVM extension, including its root/sysroot and feature-override tags.
Read the [2.0.0 migration guide](docs/migration-2.0.0.md). CI verifies Bazel 8/9
and a distinct `latest` release; Bazel 7 is no longer tested.

### 1.13.0: prerelease selection

`first` / `latest` selectors now require an explicit opt-in to select
prereleases. Exact pins, including RC pins, are unchanged. Read the
[1.13.0 migration guide](docs/migration-1.13.0.md) for the required configuration
changes, range choices, and RC ordering under SemVer.

### Before 0.10.1: repository rename

The repository rename changed the checksums and `strip_prefix` values of generated
source archives for releases before 0.10.1. Read the
[repository rename notes](REPO_RENAME.md) for the updated values. Releases starting
with 0.10.1 provide stable release artifacts instead.

## Contributing

See the [contributor guide](CONTRIBUTING.md) for local tests, CI scenarios and
review contacts.

## Related projects and resources

### Prior art

- [Bazel C++ toolchain configuration tutorial](https://bazel.build/tutorials/ccp-toolchain-config).
- [vsco/bazel-toolchains](https://github.com/vsco/bazel-toolchains).

### Related projects

- [hermeticbuild/hermetic-llvm](https://github.com/hermeticbuild/hermetic-llvm) —
  a newer project sharing many of `toolchains_llvm`'s goals, with an additional
  focus on strictly hermetic, fast C/C++ builds and cross-compilation. It combines
  compact prebuilt compiler tools with Bazel-managed target headers and runtimes,
  without user-supplied sysroots.
