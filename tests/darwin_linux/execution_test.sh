#!/usr/bin/env bash
set -euo pipefail
binary="${TEST_SRCDIR}/${TEST_WORKSPACE}/$1"
expect() {
  local status="$1" expected="$2" actual=0 output
  shift 2
  output="$("${binary}" "$@" 2>&1)" || actual=$?
  if [[ ${actual} != "${status}" || ${output} != "${expected}" ]]; then
    printf >&2 'Expected %s / %s; got %s / %s\n' "${status}" "${expected}" "${actual}" "${output}"
    exit 1
  fi
}
expect 0 'sum=42 exception=ok' 19 23 0
expect 37 'sum=-3 exception=ok' -10 7 37
expect 255 'sum=0 exception=ok' 0 0 255
expect 64 'invalid arguments' invalid 23 0
expect 64 'usage: payload <integer> <integer> <exit-code>'
