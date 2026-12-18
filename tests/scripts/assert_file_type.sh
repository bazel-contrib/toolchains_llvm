#!/usr/bin/env bash
set -euo pipefail
# Do not tee to /dev/stderr: if stderr is a regular log, tee truncates it.
description="$(file -- "$1")"
printf '%s\n' "${description}"
grep -Eq -- "$2" <<<"${description}"
