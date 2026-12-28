#!/bin/bash
set -euo pipefail
if [[ ${1:-} == runtime ]]; then
  shift
  exec python3 "$(dirname "${BASH_SOURCE[0]}")/build_runtime.py" "$@"
fi
exec python3 "$(dirname "${BASH_SOURCE[0]}")/update_distributions.py" "$@"
