"""Build a native, versioned musl C sysroot from a reviewable patch manifest."""

import argparse
import json
import os
from pathlib import Path
import platform
import re
import shutil
import subprocess
import tempfile

from build_runtime import ROOT, SHA256_RE, download, sha256

KERNEL_ARCH = {"aarch64": "arm64", "x86_64": "x86"}
MANIFEST = ROOT / "toolchain/musl.json"


def validate(recipe):
    version = recipe["musl_version"]
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or not recipe["musl"]["url"].endswith(
            f"/musl-{version}.tar.gz"):
        raise ValueError("musl source must match musl_version")
    if type(recipe["revision"]) is not int or recipe["revision"] < 1:
        raise ValueError("expected a positive sysroot revision")
    seen = set()
    for entry in [recipe["musl"], recipe["linux"], *recipe["patches"]]:
        if not SHA256_RE.fullmatch(entry["sha256"]) or not entry["url"].startswith("https://"):
            raise ValueError("expected an HTTPS source and SHA-256")
        if entry["sha256"] in seen:
            raise ValueError("duplicate source or patch")
        seen.add(entry["sha256"])
    for patch in recipe["patches"]:
        if not patch["advisory"].strip() or not patch["description"].strip():
            raise ValueError("each patch needs an advisory and description")


def fetch(entry, cache):
    # Different advisory attachments have the same basename (often just '1').
    directory = cache / entry["sha256"]
    directory.mkdir(parents=True, exist_ok=True)
    return download(entry["url"], entry["sha256"], directory)


def unpack(archive, dest):
    dest.mkdir()
    subprocess.run(["tar", "-xf", archive, "--strip-components=1", "-C", dest], check=True)


def build(recipe, arch, jobs, work, cache):
    source, kernel, root = work / "musl", work / "linux", work / "sysroot"
    unpack(fetch(recipe["musl"], cache), source)
    for patch in recipe["patches"]:
        print(patch["advisory"], patch["description"], flush=True)
        subprocess.run(["git", "apply", fetch(patch, cache)], cwd=source, check=True)
    unpack(fetch(recipe["linux"], cache), kernel)
    make = ["make", "-s", f"-j{jobs}"]
    subprocess.run([*make, f"ARCH={KERNEL_ARCH[arch]}", f"INSTALL_HDR_PATH={root}/usr", "headers_install"],
                   cwd=kernel, check=True)
    subprocess.run(["./configure", "--prefix=/usr", "--disable-wrapper"], cwd=source, check=True)
    subprocess.run([*make, f"DESTDIR={root}", "install-libs", "install-headers"], cwd=source, check=True)
    # The target's absolute interpreter symlink would resolve against the build host.
    loader = root / f"lib/ld-musl-{arch}.so.1"
    if not loader.is_symlink():
        raise ValueError(f"expected a musl loader for {arch}")
    loader.unlink()
    licenses = root / "usr/share/licenses"
    licenses.mkdir(parents=True)
    shutil.copyfile(source / "COPYRIGHT", licenses / "musl-COPYRIGHT")
    shutil.copyfile(kernel / "LICENSES/preferred/GPL-2.0", licenses / "GPL-2.0")
    shutil.copyfile(kernel / "LICENSES/exceptions/Linux-syscall-note", licenses / "Linux-syscall-note")
    return root


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=MANIFEST)
    parser.add_argument("--output", type=Path, default=Path("dist/musl"))
    parser.add_argument("--distdir", type=Path)
    parser.add_argument("--jobs", type=int, default=os.cpu_count() or 1)
    args = parser.parse_args()
    arch = platform.machine()
    if platform.system() != "Linux" or arch not in KERNEL_ARCH:
        parser.error("build on native x86_64 or aarch64 Linux")
    recipe = json.loads(args.manifest.read_bytes())
    # The published archive hashes cannot be part of their own input.
    recipe.pop("archives", None)
    validate(recipe)
    os.environ["SOURCE_DATE_EPOCH"] = "0"
    os.environ["LC_ALL"] = "C"
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp).resolve()
        cache = args.distdir.resolve() if args.distdir else work / "inputs"
        root = build(recipe, arch, args.jobs, work, cache)
        (root / "usr/share/musl.json").write_text(json.dumps(recipe, indent=2) + "\n")
        args.output.mkdir(parents=True, exist_ok=True)
        name = f"musl-sysroot-{recipe['musl_version']}-{arch}-r{recipe['revision']}.tar.zst"
        archive = args.output / name
        subprocess.run(["tar", "--sort=name", "--mtime=@0", "--owner=0", "--group=0", "--numeric-owner",
                        "--mode=u+rwX,go+rX,go-w", "--zstd", "-cf", archive, "-C", root, "usr"], check=True)
        print(sha256(archive), name)


if __name__ == "__main__":
    main()
