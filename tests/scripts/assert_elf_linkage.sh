#!/usr/bin/env bash
# Check the requested mode, not merely whether an arbitrary ELF can be run.
set -euo pipefail
binary="$1"
expected="$2"
case "${expected}" in
dynamic | static) ;;
*)
  echo >&2 "Unknown expected ELF linkage: ${expected}"
  exit 1
  ;;
esac
headers="$(readelf -l "${binary}")"
dynamic="$(readelf -d "${binary}")"
has_interpreter=0
has_needed=0
if grep -q '^[[:space:]]*INTERP[[:space:]]' <<<"${headers}"; then has_interpreter=1; fi
if grep -q '(NEEDED)' <<<"${dynamic}"; then has_needed=1; fi
if [[ ${expected} == static && (${has_interpreter} == 1 || ${has_needed} == 1) ]] ||
  [[ ${expected} == dynamic && (${has_interpreter} == 0 || ${has_needed} == 0) ]]; then
  printf >&2 'Expected %s ELF linkage for %s (PT_INTERP=%s, DT_NEEDED=%s)\n' \
    "${expected}" "${binary}" "${has_interpreter}" "${has_needed}"
  exit 1
fi
