"""Curate runtime catalogues from a verified production run."""

import argparse
from datetime import date
import json
from pathlib import Path
import re

from build_runtime import ARCHES, DARWIN, ROOT, sha256, write_json
from update_distributions import fetch_json, format_files, github_token

REPO = "bazel-contrib/toolchains_llvm"
DOWNLOAD = f"https://github.com/{REPO}/releases/download"
RELEASE = f"https://api.github.com/repos/{REPO}/releases/tags"
GLIBC = ("2.28", "2.39")
SANITIZERS = ("asan", "msan", "tsan", "ubsan")
MUSL = "musl-1.2.6"


def variants():
    for version in GLIBC:
        for profile in ("base", *SANITIZERS):
            yield "glibc-" + version, profile
    yield MUSL, "base"


def filename(libc, profile, version):
    suffix = "" if profile == "base" else "-" + profile
    return f"{version}-linux-{libc}{suffix}.json"


def checked_pair(folder, published):
    pins = list(folder.glob("*.json"))
    if len(pins) != 1:
        raise ValueError(f"expected one runtime catalogue in {folder}")
    pin = pins[0]
    archive = pin.with_suffix(".tar.zst")
    for file in (pin, archive):
        if published.get(file.name) != "sha256:" + sha256(file):
            raise ValueError(f"missing or different public asset: {file.name}")
    return pin, archive, json.loads(pin.read_text())


def collect(directory, version, published, tag):
    """Validate the complete matrix before writing any catalogue."""
    if not re.fullmatch(r"[0-9]+[.][0-9]+[.][0-9]+", version):
        raise ValueError("expected an LLVM release X.Y.Z")
    catalogs = {}
    for libc, profile in variants():
        name = filename(libc, profile, version)
        family, baseline = libc.split("-")
        entries = {}
        env = "musl" if libc == MUSL else "gnu"
        for arch in ARCHES:
            folder = directory / f"llvm-runtime-{arch}-{libc}-{profile}"
            pin, archive, data = checked_pair(folder, published)
            key = "linux-" + arch
            if data.get("schema_version") != 2 or list(data.get("target_runtimes", {})) != [key]:
                raise ValueError(f"unexpected targets in {pin}")
            entry = data["target_runtimes"][key]
            triple = f"{arch}-unknown-linux-{env}"
            revision = entry.get("revision")
            compatible = entry.get("compatible_compilers")
            expected = f"llvm-runtime-{version}-{arch}-linux-{libc}-{profile}-r{revision}.tar.zst"
            if ((profile == "asan" and entry.get("asan_ubsan") is not True) or
                    entry["version"] != version or entry["triple"] != triple or entry["profile"] != profile or
                    type(revision) is not int or revision < 1 or entry.get(family + "_version") != baseline or
                    ("glibc_version" in entry and "musl_version" in entry) or entry.get("libcxx_abi") != 1 or
                    (profile != "asan" and "asan_ubsan" in entry) or
                    ("fat_lto" in entry and (profile != "base" or entry["fat_lto"] is not True)) or
                    not isinstance(compatible, list) or version not in compatible or
                    entry.get("compiler_rt_version", version) != version or
                    entry["url"] != f"{DOWNLOAD}/{tag}/{expected}" or archive.name != expected or
                    "sha256:" + entry["sha256"] != published[archive.name]):
                raise ValueError(f"unexpected runtime identity or checksum in {pin}")
            entries[key] = entry
        catalogs[name] = dict(schema_version=2, target_runtimes=entries)
        if profile == "base" and libc != MUSL:
            catalogs[name]["sanitizer_catalogs"] = {
                feature: filename(libc, feature, version) for feature in SANITIZERS
            }
    darwin = directory / "llvm-runtime-aarch64-darwin-base"
    if darwin.exists() or any("-aarch64-apple-darwin-" in asset for asset in published):
        pin, archive, data = checked_pair(darwin, published)
        if data.get("schema_version") != 1 or list(data.get("target_runtimes", {})) != ["darwin-aarch64"]:
            raise ValueError(f"unexpected Darwin catalogue in {pin}")
        entry = data["target_runtimes"]["darwin-aarch64"]
        runtime = entry["version"]
        revision = entry["revision"]
        expected = f"llvm-runtime-{runtime}-{DARWIN}-r{revision}.tar.zst"
        if (not re.fullmatch(r"[0-9]+[.][0-9]+[.][0-9]+", runtime) or type(revision) is not int or revision < 1 or
                entry["triple"] != DARWIN or entry["profile"] != "base" or "libcxx_abi" in entry or
                version not in entry["compatible_compilers"] or version.split(".")[0] != runtime.split(".")[0] or
                entry["url"] != f"{DOWNLOAD}/{tag}/{expected}" or archive.name != expected or
                "sha256:" + entry["sha256"] != published[archive.name]):
            raise ValueError(f"unexpected Darwin runtime identity or checksum in {pin}")
        catalogs[f"{runtime}-darwin.json"] = data
    return catalogs


def release_notes(catalogs, version, published_at, run_id):
    """Return the release title and the downloads for the verified batch."""
    day = date.fromisoformat(published_at[:10])
    title = f"LLVM {version} Linux runtimes ({day})"
    darwin = ""
    for catalog in catalogs.values():
        entry = catalog["target_runtimes"].get("darwin-aarch64")
        if entry:
            title = f"LLVM {version} runtimes for Linux and macOS ({day})"
            url = entry["url"]
            darwin = (
                f"\n### macOS arm64\n\n[LLVM {entry['version']} compiler-rt and libLTO]({url}) · "
                f"[JSON]({url.removesuffix('.tar.zst')}.json). Tested with hermetic LLVM {version}. "
                "Uses libc++ and libSystem from the Apple SDK. MemorySanitizer requires Linux.\n"
            )
    rows = []
    purposes = {
        "base": "Ordinary builds, ThinLTO and profile-guided optimization.",
        "asan": "AddressSanitizer and libFuzzer. Use `--features=asan` alone or with `--features=ubsan`.",
        "ubsan": "UndefinedBehaviorSanitizer alone. Use `--features=ubsan`.",
        "tsan": "ThreadSanitizer for data races. Use `--features=tsan`.",
        "msan": "MemorySanitizer with instrumented libc++ and libc++abi. Use `--features=msan`.",
    }
    for libc, profile in variants():
        entries = catalogs[filename(libc, profile, version)]["target_runtimes"]
        purpose = purposes[profile] if libc != MUSL else "Static or dynamic binaries with a separate musl C sysroot."
        if all(pin.get("fat_lto") for pin in entries.values()):
            purpose += " Includes FatLTO libc++ and libc++abi."
        cells = [libc.replace("-", " "), profile, purpose]
        for arch in ARCHES:
            entry = entries["linux-" + arch]
            url = entry["url"]
            cells.append(f"[`r{entry['revision']}` archive]({url}) · [JSON]({url.removesuffix('.tar.zst')}.json)")
        rows.append("| " + " | ".join(cells) + " |")
    template = Path(__file__).with_name("runtime_release_notes.txt").read_text()
    return title, template.format(version=version, repo=REPO, run_id=run_id, rows="\n".join(rows), darwin=darwin)


def write_index(output):
    """List base catalogues across all curated runtime releases."""
    files = sorted(
        path.name for path in output.glob("[0-9]*.json")
        if all(pin["profile"] == "base" for pin in json.loads(path.read_text())["target_runtimes"].values())
    )
    index = output / "index.json"
    write_json(index, files)
    return index


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path, help="directory containing the downloaded workflow artifacts")
    parser.add_argument("--version", required=True)
    parser.add_argument("--release-tag", required=True)
    parser.add_argument("--notes", type=Path, help="write a reviewable Markdown release description")
    parser.add_argument("--run-id", type=int, help="successful publication run for the release notes")
    args = parser.parse_args()
    if args.notes and (not args.run_id or args.run_id < 1):
        parser.error("--notes requires a positive --run-id")
    tag = args.release_tag
    if not re.fullmatch(r"llvm-runtimes-" + re.escape(args.version) + r"-[0-9]{8}", tag):
        parser.error("expected llvm-runtimes-<version>-YYYYMMDD")
    release = fetch_json(f"{RELEASE}/{tag}", github_token())
    if release["tag_name"] != tag or release["draft"] or not release["published_at"]:
        parser.error("expected a published runtime release with the requested tag")
    published = {a["name"]: a["digest"] for a in release["assets"] if a["state"] == "uploaded"}
    output = ROOT / "toolchain/distributions/runtimes"
    catalogs = collect(args.directory, args.version, published, tag)
    if args.notes:
        title, notes = release_notes(catalogs, args.version, release["published_at"], args.run_id)
        args.notes.write_text(notes)
        print(title)
    for name, data in catalogs.items():
        write_json(output / name, data)
    format_files(ROOT, [output / name for name in catalogs] + [write_index(output)])


if __name__ == "__main__":
    main()
