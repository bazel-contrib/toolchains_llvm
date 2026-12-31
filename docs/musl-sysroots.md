# Patched musl sysroots

The [sysroot manifest](../toolchain/musl.json) lists the musl release,
Linux UAPI headers and all patches in application order. It also pins the
resulting archives for x86-64 and AArch64. Each patch has an advisory or
change ID, a description, a URL and a SHA-256. Multiple patches can address
one advisory. Both architectures use the same inputs.

The ABI selector stays at `musl_version = "1.2.6"` across patch releases.
The sysroot revision changes independently of the LLVM runtime revision.
The archive contains C headers, startup objects, static and shared libc,
licenses and the manifest. Only the output `archives` field is omitted from the
embedded copy to avoid a circular checksum. Inspect it before use with

```sh
tar --zstd -xOf musl-sysroot-1.2.6-x86_64-r1.tar.zst usr/share/musl.json
```

## Build with a different patch set

Copy the manifest, remove `archives` and edit its `patches` array.
Append an entry for each reviewed patch. Use the raw attachment URL and the digest of its original
bytes. The builder applies entries in order with `git apply` and stops on
a checksum mismatch or a failed patch. Increment `revision` whenever the
inputs or build change. The patches apply to musl before compilation.

Build on Linux x86-64 or AArch64 with Python 3, GCC, GNU Make, Git, GNU tar,
xz, rsync and zstd. Supply a custom manifest as follows.

```sh
python3 utils/build_musl_sysroot.py --manifest my-musl.json --output dist/custom
bash tests/scripts/check_musl_sysroot.sh dist/custom/*.tar.zst my-musl.json
```

Omit `--manifest` to use the checked-in manifest. Use `--distdir` to retain
verified downloads between builds. For a custom deployment, supply the
unpacked C sysroot explicitly with `llvm.sysroot` and a matching musl
target triple and C++ runtime. No patches run during a consumer's build.

## Publish a revision

1. Check the [musl advisories](https://musl.libc.org/), update the manifest
   and increment `revision`. Remove `archives` while preparing the release.
2. Run the [musl sysroots workflow](../.github/workflows/musl.yml) on the
   candidate commit. Both native jobs compare the embedded recipe and run
   static and dynamic C executables. Download the two artifacts from the
   same successful run and check the SHA-256 values against the build logs.
3. Set `archives.x86_64` and `archives.aarch64` in `toolchain/musl.json`.
   Each entry needs the final `url` and `sha256` of its tested archive.
   Tag the build commit as `musl-sysroots-<musl version>-r<revision>`.
   Publish the two archives and the completed `musl.json` in a separate
   GitHub release with `--latest=false`. Never replace a published revision.
4. Verify the public assets and commit the completed manifest. The workflow
   now also checks that Bazel and the runtime builder select the published
   C library and runs C++ programs with the existing LLVM runtime.

Relink statically linked applications after a libc update. For dynamic
executables, update the musl loader on the deployment target.
