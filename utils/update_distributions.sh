#!/bin/bash
set -euo pipefail
if [[ ${1:-} == runtime ]]; then
  shift
  exec python3 "$(dirname "${BASH_SOURCE[0]}")/build_runtime.py" "$@"
elif [[ ${1:-} == runtime-catalogues ]]; then
  shift
  exec python3 "$(dirname "${BASH_SOURCE[0]}")/runtime_catalogues.py" "$@"
fi
exec python3 "$(dirname "${BASH_SOURCE[0]}")/update_distributions.py" "$@"
