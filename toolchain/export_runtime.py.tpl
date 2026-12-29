#!/usr/bin/env python3
# Copyright 2026 The Bazel Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Export the exact downloaded bytes, without repacking or changing pins."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
from urllib.parse import urlsplit


def digest(path):
    with path.open("rb") as stream:
        result = hashlib.sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(block)
        return result.hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    data = json.loads(%{catalogue})
    pin = next(iter(data["target_runtimes"].values()))
    name = Path(urlsplit(pin["url"]).path).name
    if not name.endswith(".tar.zst") or name == ".tar.zst":
        parser.error("expected a .tar.zst runtime archive")
    runfiles = Path(os.environ.get("RUNFILES_DIR", sys.argv[0] + ".runfiles"))
    archive = runfiles / %{archive}
    out = Path(os.environ.get("BUILD_WORKSPACE_DIRECTORY", os.getcwd())) / args.output
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out) as pending:
        temp = Path(pending) / name
        shutil.copyfile(archive, temp)
        if digest(temp) != pin["sha256"]:
            parser.error("runtime archive failed SHA-256 verification")
        catalog = temp.with_suffix("").with_suffix(".json")
        catalog.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
        for item in (temp, catalog):
            dest = out / item.name
            if dest.is_symlink() or (dest.exists() and digest(dest) != digest(item)):
                parser.error(f"refusing to replace {dest}")
        for item in (temp, catalog):
            dest = out / item.name
            if not dest.exists():
                os.link(item, dest)
            print(dest)


if __name__ == "__main__":
    main()
