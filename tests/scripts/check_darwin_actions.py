"""Validate real Linux/native Darwin archive and linker action arguments."""

import json
import sys


def validate(document):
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
        if not args[0].endswith("/libtool") or "-static" not in args:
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
    with open(sys.argv[1], encoding="utf-8") as stream:
        archives, links = validate(json.load(stream))
    print(f"Verified {archives} Darwin archive and {links} executable link actions")
