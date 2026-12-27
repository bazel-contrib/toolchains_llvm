#!/bin/bash
# Publish only the verified runtime artifacts from this workflow run.
set -euo pipefail
[[ $# == 2 ]] || {
  echo "Supply both verified artifact directories" >&2
  exit 1
}
base="${GITHUB_SERVER_URL:?}/${GH_REPO:?}/releases/download/${RELEASE:?}"
assets="$(gh release view "${RELEASE}" --json assets --jq '.assets[].name')"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT

verify_asset() {
  local url="${base}/${1##*/}"
  curl --fail --silent --show-error --location --retry 4 --retry-all-errors "${url}" -o "${tmp}/download"
  cmp "${1}" "${tmp}/download" || {
    echo "Release asset differs from the tested artifact: ${url}" >&2
    exit 1
  }
}

# Preflight both pairs and any existing release assets before uploading.
archives=()
catalogues=()
for dir in "$@"; do
  pins=("${dir}"/*.json)
  [[ ${#pins[@]} == 1 && -f ${pins[0]} ]] || {
    echo "Expected one catalogue in ${dir}" >&2
    exit 1
  }
  pin="${pins[0]}"
  archive="${pin%.json}.tar.zst"
  digest="$(jq -er --arg url "${base}/${archive##*/}" \
    '.target_runtimes["linux-x86_64"] | select(.url == $url) | .sha256' "${pin}")"
  echo "${digest}  ${archive}" | shasum -a 256 --check
  archives+=("${archive}")
  catalogues+=("${pin}")
done
[[ ${archives[0]##*/} != "${archives[1]##*/}" ]] || {
  echo "Duplicate runtime revision" >&2
  exit 1
}
for file in "${archives[@]}" "${catalogues[@]}"; do
  if grep -Fxq -- "${file##*/}" <<<"${assets}"; then
    verify_asset "${file}"
  fi
done

# Upload every archive before exposing its pin. A retry downloads the
# same artifacts and completes only missing uploads, without --clobber.
for file in "${archives[@]}" "${catalogues[@]}"; do
  if ! grep -Fxq -- "${file##*/}" <<<"${assets}"; then
    gh release upload "${RELEASE}" "${file}"
    verify_asset "${file}"
  fi
done
