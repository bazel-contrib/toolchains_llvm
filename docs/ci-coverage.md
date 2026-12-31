# CI scenarios and runner allocation

The Tests workflow has 33 allocations including commit verification and
the final required check. It runs three native groups on `macos-26`,
fourteen Linux x86-64 groups, one native Linux ARM64 group, three extra
Linux standard-library groups, nine Linux distribution/container cases and lint.
Previously it had 113 allocations, including 38 macOS and 41 WORKSPACE legs.
These are allocation counts, not measured runner-minute savings.

Lint and all test groups wait for GitHub to verify every PR commit. The
required check fails if verification fails, even when every test is skipped.
The separate LLVM runtimes workflow checks the same signatures before
deciding whether to build its [optional runtime matrix](../CONTRIBUTING.md#request-runtime-builds).
The musl sysroot workflow also waits for verification. A new musl recipe
can build its sysroots before publication. Pinning those archives in
`toolchain/musl.json` also triggers Linux runtime builds.

## Scenario mapping

The executable inventory is [ci_suites.py](../tests/scripts/ci_suites.py).
`python3 tests/scripts/run_ci.py macos apple-tooling --list` prints a group's exact
commands without executing or downloading anything.

The first cleanup stage reduced native allocations to nine. The Darwin follow-up
packs the same native scenarios into three groups: `compatibility` (quick,
core8/core9), `apple-tooling` (linkers, distributions, llvm22), and `consumers`
(features, external, cross, plus the new generated-SDK comparison). The original
group names below identify scenarios, not additional runner allocations. A
regression test compares the complete before/after native scenario lists.

| Previous job family                        | New required group / retained behavior                                                                                                                              |
| ------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| distribution_scripts_test, cc_wrapper_test | quick on Linux and macOS; preserve native shell/Python parity                                                                                                       |
| toolchain_test                             | quick on both hosts with 8/9/latest; retain native host and Bazel-version coverage                                                                                  |
| test                                       | core8 and core9 on both hosts; separate Wasm scenario on each supported Bazel binary                                                                                |
| lsan_macos_test, cpp_modules_test          | llvm22; modules on both hosts, native macOS LSan                                                                                                                    |
| llvm_23_archive_test                       | distributions on both hosts, exact 9.2/xz and 9.3/zstd cases                                                                                                        |
| hermetic_llvm_test                         | distributions on both hosts, including Bazel 8's legacy input layout, package revisions and negative policies                                                       |
| darwin_thin_lto_test                       | macOS linkers, 8/9/latest; retain positive/negative and target/exec tests                                                                                           |
| feature_override_test                      | features on both hosts, including the former 8/WORKSPACE case ported to Bzlmod                                                                                      |
| local_linker_test, unsupported_msan_test   | linkers; unsupported MSan remains a native macOS failure test                                                                                                       |
| target_system_name_test                    | Linux musl; retain separate compile/link checks, ABI metadata and runtime roots                                                                                     |
| mold_linker_test                           | Linux linkers; optional module inference plus the full ordinary C/C++ suite with manual catalog selection and no mold dependency                                    |
| external_test                              | external on both hosts and all three additional Linux stdlib variants                                                                                               |
| container_test                             | Same nine distribution/sysroot scripts, without the repeated dependency-mode axis                                                                                   |
| xcompile_test                              | cross on both hosts; retain dynamic/static and x86_64/AArch64 target cases; additionally execute outputs on Linux using native/QEMU and the declared sysroot loader |
| abs_paths_test, sys_paths_test             | Linux absolute/system groups                                                                                                                                        |
| msan_test                                  | Linux msan, including C and C++ execution/instrumentation checks                                                                                                    |
| msan_catalogue_test                        | cross; native/cross/negative cases, former 7/WORKSPACE legacy-layout checks moved to 8/Bzlmod                                                                       |
| Darwin SDK / guest                         | New Linux darwin-guest and native macOS consumers scenarios on Bazel 8/9/latest; C/C++ archiving/linking/execution and a source-built Darwin tool                   |
| required_checks_done                       | Same branch-protection check name; every new group is required                                                                                                      |

Only WORKSPACE/Bazel 7 repetitions and identical resolved-version aliases are
removed. Different standard libraries, operating systems, input layouts and
fixed extraction-version boundaries are not interchangeable scenarios.

The ordinary native test compiler is LLVM 19. When the active SDK's TAPI stubs
advertise `arm64e.x1`, a test-only feature override selects Apple ld for both
target and execution configurations. LLVM 19's packaged LLD cannot parse that
format. Older SDKs retain the original packaged-linker execution path; one
additional native linker scenario explicitly verifies the known packaged-LLD
rejection on newer SDKs. This does not change the library's linker defaults.

The PCRE external-consumer scenario also builds M4 from source. Its test-module
patch makes gnulib check the actual `posix_spawn_file_actions_addchdir` link symbol
instead of guessing availability from the macOS deployment target. This avoids
conflicting system/replacement spawn declarations on newer SDKs; the real
PCRE/M4 build remains part of native coverage.

## Native builds and reproducibility

The `linux_arm64` job checks for an AArch64 host and runs
`python3 tests/scripts/run_ci.py linux arm64`. It builds and executes the
C/C++ standard-library test on a native Ubuntu ARM64 runner. The pinned
hermetic-LLVM compiler package avoids dependencies on the x86-64 compatibility
packages installed by the other Linux jobs.

Linux x86-64 and macOS also run the same scenario in the distributions group.
Each invocation builds and executes the test in two separate Bazel output
bases with disk and remote action caches disabled. It compares both static
archives and the executable byte for byte on the same host. This covers the
fixture's default build mode, including Darwin archiving. It does not compare
different SDKs, hosts or debug configurations.

## Failure handling and resource policy

Groups run sequentially and continue independent scenarios after failure. Each
scenario has a complete log, resolved Bazel version, exit status and duration.
Each invocation has its own `ci-results/<host>-<group>/run-*/` directory, printed
by the driver. Selected reruns and overlapping local invocations do not replace
earlier `results.json` files or mix their logs. A signalled child is a scenario
failure, not a driver cancellation; independent scenarios still run.
Each results snapshot is published by atomic replacement, so interruption cannot
truncate the last complete record of earlier outcomes or recovery information.
JSON results and logs are uploaded even if the group fails. Successful, failed
and cancelled scenarios stop and wait for the whole child process group
(including survivors after its leader exits) before reclaiming outputs. The gate rejects
failures/cancellations/skipped required groups, missing dependencies, and more
than three native macOS allocations. Python regressions exercise these contracts.

One cancellation controller is installed before spawn and retained through wait
and cleanup; startup and cleanup handoffs cannot skip the registered drain.
Cancellation is deferred during the bounded TERM/KILL drain and propagated after
shutdown is confirmed. If shutdown cannot be confirmed, the driver stops,
retains its output/download directories and prints their paths for runner
teardown or explicit recovery, with any known group ID in the result record; it does
not delete files under a surviving child.

The default runner uses a 1 GiB batch JVM, four jobs and a 4 GiB local action-
memory budget. Every scenario owns a temporary Bazel output root, reclaimed on
completion; compressed checksum-keyed downloads are shared for that group only.
The extracted-repository cache is explicitly disabled so it cannot retain large
compiler copies outside each scenario's output root.
Shared compiler-root fixtures explicitly retain their runtime-library inputs
for both compilation and linking, rather than depending on a local installation
being accessible outside the action sandbox.
It does not erase a user's global Bazel cache or leave idle servers in several
fixture workspaces. Bazelisk is version/checksum pinned and reused locally.
Executable reuse is limited to the invocation's caller-owned private directory;
standalone scripts always fetch verified bytes instead of trusting a shared
temporary-directory cache hit. Symlinked or foreign-owned entries are rejected.
GitHub Actions uses its disk-backed `RUNNER_TEMP` directory. For local Linux
hosts with a RAM-backed `/tmp`, set `CI_BAZEL_TEMP_ROOT` to an existing task-owned
disk directory if needed; LLVM extractions can be several gigabytes.

Measure actual durations, peak disk/memory and download volume from CI before
claiming a performance improvement. BCR presubmits remain a separate release
validation matrix and are not hidden within the three-job macOS budget.

Only Linux `core8`, `core9`, `cross` and `msan` groups lower mmap entropy for
older sanitizer shadow mappings. Container groups retain the same workaround
because their default suites run sanitizers against the host kernel. Other
groups leave the disposable runner's address-space randomization unchanged.

## Darwin-on-Linux equivalence boundary

The [comparison fixture](darwin-linux.md) runs the same source/tests with a
generated macOS arm64 SDK on both hosts. Its Linux run executes Mach-O binaries
and a source-built Darwin generator, not just a compile-only smoke test.
The Linux fixture uses a pinned source-built Kido CLI with host-aligned TCG
time, checks the clock configuration and actual CLI action input, and requires
three independent functional repetitions to pass. It does not retry payload
failures. The released runner and its VM cleanup remain unchanged.
Existing Xcode SDK, Apple-linker/libLTO, sanitizer and external-consumer scenarios
still run natively. No existing native scenario has been removed on the basis
of this smaller fixture. Three allocations are achieved by sequential packing;
this may increase the critical path, not reduce total native runner minutes.

`darwin-*` currently means macOS in this project. Other Apple target SDKs and a
reduced Darwin guest are distinct configurations. Extend the measured comparison
before moving any further native scenarios. Rebalance using actual Actions
durations; do not claim a performance improvement from allocation counts alone.
