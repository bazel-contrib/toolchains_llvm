# Patched musl sysroots

The [source manifest](../toolchain/musl.json) lists the musl release,
Linux UAPI headers and every patch in application order. Each patch has an
advisory or change ID, a description, a URL and a SHA-256. Multiple patches
can address one advisory. Both architectures use the same manifest.

The ABI selector stays at `musl_version = "1.2.6"` across patch releases.
The sysroot revision changes independently of the LLVM runtime revision.
The archive contains C headers, startup objects, static and shared libc,
licenses and the manifest. Only the output `archives` field is omitted from the
embedded copy to avoid a circular checksum. Inspect it before use with

```sh
tar --zstd -xOf musl-sysroot-1.2.6-x86_64-r1.tar.zst usr/share/musl.json
```

## Build with a different patch set

Copy the manifest and edit its `patches` array. Append a new entry for each
reviewed patch. Use the raw attachment URL and the digest of its original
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

Review the [musl advisories](https://musl.libc.org/) and update the manifest.
The [musl sysroots workflow](../.github/workflows/musl.yml) builds the same
recipe on both native Linux architectures. Each job compares the embedded
manifest and runs static and dynamic C programs against the unpacked archive.

Use the two tested artifacts from a single successful run. Tag their source
commit as `musl-sysroots-<musl version>-r<revision>`. Publish the archives
and `musl.json` as a separate GitHub release with `--latest=false`.
Verify the published bytes, then update the manifest's `archives` entries. Never replace
a published revision. Relink statically linked applications after a libc
update. Dynamic deployments must update the musl loader on the target.
