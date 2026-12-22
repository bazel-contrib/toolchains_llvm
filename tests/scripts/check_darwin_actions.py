"""Validate real Linux/native Darwin archive and linker action arguments."""

import argparse
import json


def validate(document, expected_archiver, *, absolute=False):
    # Kido also builds Linux launcher dependencies. Check the transitioned
    # fixture targets, not unrelated host C++ links in their transitive deps.
    targets = {str(t["id"]) for t in document.get("targets", [])
               if t["label"].split("//")[-1] in (":payload", ":c_part")}
    actions = [a for a in document.get("actions", []) if str(a.get("targetId")) in targets]
    archives = [a["arguments"] for a in actions if a.get("mnemonic") == "CppArchive"]
    links = [a["arguments"] for a in actions if a.get("mnemonic") == "CppLink"]
    if not archives or not links:
        raise ValueError("Expected both Darwin archive and executable link actions")
    for args in archives:
        if args[0] != expected_archiver:
            raise ValueError("Darwin archive must use the configured archiver " + expected_archiver + ": " + repr(args))
        wrapper = args[0].endswith("/libtool")
        absolute_binary = args[0].startswith("/") and args[0].endswith("/llvm-libtool-darwin")
        if absolute and not absolute_binary:
            raise ValueError("Absolute Darwin archive must invoke llvm-libtool-darwin directly: " + repr(args))
        if not (wrapper or absolute_binary) or "-static" not in args:
            raise ValueError("Darwin archive must use bundled libtool with -static: " + repr(args))
    for args in links:
        # Linux Clang selects ld64.lld from the Darwin triple with -fuse-ld;
        # the native macOS wrapper also emits an explicit --ld-path.
        if "-fuse-ld=lld" not in args and not any("ld64.lld" in arg for arg in args):
            raise ValueError("Expected the packaged LLD linker")
        if not any("arm64-apple-macosx13.0" in arg for arg in args):
            raise ValueError("Missing Darwin arm64 target triple")
        if "-isysroot" not in args:
            raise ValueError("Missing Darwin SDK")
        if any(any(flag in arg for flag in ("--build-id", "--hash-style", "-z,relro", "--start-lib")) for arg in args):
            raise ValueError("ELF flags leaked into a Darwin action: " + repr(args))
    return len(archives), len(links)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("actions")
    parser.add_argument("--expected-archiver", required=True)
    parser.add_argument("--absolute", action="store_true")
    options = parser.parse_args()
    with open(options.actions, encoding="utf-8") as stream:
        archives, links = validate(json.load(stream), options.expected_archiver, absolute=options.absolute)
    print(f"Verified {archives} Darwin archive and {links} executable link actions")
