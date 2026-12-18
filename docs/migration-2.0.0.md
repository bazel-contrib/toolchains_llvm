# Migrating to toolchains_llvm 2.0.0

2.0.0 is the planned post-1.15.0 release, targeting January alongside Bazel 10
without depending on its release date. Installation is Bzlmod-only:
WORKSPACE setup and `bazel_toolchain_dependencies()` are removed. Compiler,
linker, catalog, sysroot and feature-override behavior is otherwise retained.

## Replace dependency bootstrap

Delete the toolchains_llvm WORKSPACE archive/dependency declarations. Add the
module to `MODULE.bazel`, configure its extension, and register the toolchains:

```starlark
bazel_dep(name = "toolchains_llvm", version = "2.0.0")

llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(
    name = "llvm_toolchain",
    llvm_version = "23.1.5",
)
use_repo(llvm, "llvm_toolchain")
register_toolchains("@llvm_toolchain//:all")
```

The version shown is an available Linux/macOS ARM64 LLVM example, not support
for every execution platform; select an archive available for your hosts.
Remove `--enable_bzlmod=false` and `--enable_workspace` from Bazel invocations.
Do not load the deleted `toolchain/deps.bzl` or `setup_distributions.bzl` files.

## Migrate configuration

| WORKSPACE configuration                            | MODULE.bazel configuration                                                       |
| -------------------------------------------------- | -------------------------------------------------------------------------------- |
| `llvm_toolchain(...)`                              | `llvm.toolchain(...)`                                                            |
| `feature_overrides = [llvm_feature_override(...)]` | One `llvm.feature_override(name = ..., ...)` tag per override                    |
| `toolchain_roots = {target: root}`                 | `llvm.toolchain_root(name = ..., targets = [target], label = ... or path = ...)` |
| `target_toolchain_roots`                           | `llvm.target_toolchain_root` tags                                                |
| `sysroot` map                                      | `llvm.sysroot` tags                                                              |
| `extra_exec_compatible_with`                       | `llvm.extra_exec_compatible_with` tags with `constraints`                        |
| `extra_target_compatible_with`                     | `llvm.extra_target_compatible_with` tags with `constraints`                      |
| `extra_compiler_files` / `extra_linker_files`      | Corresponding extension tags with label inputs                                   |
| `llvm_register_toolchains()`                       | `register_toolchains("@llvm_toolchain//:all")`                                   |

For map entries with an empty key, omit `targets` (or use an empty list). Repeat
tags for distinct roots/sysroots. Keep the same toolchain `name` on every related
tag. Use exactly one of `label` and absolute `path` for execution and target roots.
Absolute target roots require an absolute execution root too, as before.
For example, preserve separate system installations with
`llvm.toolchain_root(name = "llvm_toolchain", path = "/opt/llvm")` and
`llvm.target_toolchain_root(name = "llvm_toolchain", targets = ["linux-aarch64"], path = "/opt/llvm-aarch64")`.

Move execution/target constraints to their separate tags; do not copy those
attributes into `llvm.toolchain`, where the extension replaces them with the
constraints collected from the tags. For example:

```starlark
llvm.extra_exec_compatible_with(
    name = "llvm_toolchain",
    constraints = ["@platforms//os:linux"],
)
llvm.extra_target_compatible_with(
    name = "llvm_toolchain",
    targets = ["linux-aarch64"],
    constraints = ["//platforms:target_runtime"],
)
```

See the [README](../README.md#bring-your-own-llvm) for root and sysroot details.

Module repository mappings differ from WORKSPACE names. Resolve labels through
`use_repo`; avoid hardcoded canonical repository names in build scripts. Existing
custom archives can be declared through `use_repo_rule` or the toolchain's
`urls`/catalog controls.

## Bazel versions and CI

CI tests Bazel 8, Bazel 9, and `latest` when it resolves to a different version.
Bazel 7 testing is removed; this does not by itself change the module's declared
compatibility range. Bazel 8 remains important because its action inputs differ
from Bazel 9's Merkle directory inputs.

The optional [Darwin-on-Linux example](darwin-linux.md) adds pinned SDK/guest
dependencies only in its own module; normal toolchain users do not acquire them.
It is not a replacement for Xcode or a promise of compatibility with every Apple
platform. Bazel 10 compatibility must be verified before the 2.0.0 release.
See [CI coverage](ci-coverage.md) for the scenario mapping and resource policy.
