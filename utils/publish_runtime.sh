#!/bin/bash
# Publish only the verified runtime artifacts from this workflow run.
set -euo pipefail
[[ $# -gt 0 ]] || {
  echo "Supply verified artifact directories" >&2
  exit 1
}
base="${GITHUB_SERVER_URL:?}/${GH_REPO:?}/releases/download/${RELEASE:?}"
api="repos/${GH_REPO}/releases"
release="$(gh api "${api}/tags/${RELEASE}")"
release_id="$(jq -er '.id' <<<"${release}")"
upload_url="$(jq -er '.upload_url | split("{")[0]' <<<"${release}")"
[[ ${upload_url} == "https://uploads.github.com/${api}/${release_id}/assets" ]] || {
  echo "Unexpected release upload URL" >&2
  exit 1
}
assets="$(gh api --paginate --slurp "${api}/${release_id}/assets?per_page=100")"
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

check_release() {
  local current_id
  current_id="$(gh api "${api}/tags/${RELEASE}" --jq .id)"
  [[ ${current_id} == "${release_id}" ]] || {
    echo "Release changed during publication" >&2
    exit 1
  }
}

# Preflight all pairs and any existing release assets before uploading.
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
    '.schema_version as $schema | .target_runtimes | to_entries | select(length == 1) | .[] |
     .key as $target | (.key | ltrimstr("linux-")) as $arch | .value |
     select(.url == $url) |
     select(if $target == "darwin-aarch64" then
       $schema == 1 and .triple == "aarch64-apple-darwin" and .profile == "base"
     else
       ($target == "linux-x86_64" or $target == "linux-aarch64") and
       $schema == (if has("glibc_version") or has("musl_version") then 2 else 1 end) and
       (.triple == ($arch + "-unknown-linux-gnu") or .triple == ($arch + "-unknown-linux-musl"))
     end) |
     .sha256 | select(test("^[0-9a-f]{64}$"))' "${pin}")"
  echo "${digest}  ${archive}" | shasum -a 256 --check
  archives+=("${archive}")
  catalogues+=("${pin}")
done
if ! printf '%s\n' "${archives[@]##*/}" | sort | uniq -d >"${tmp}/duplicates" || [[ -s ${tmp}/duplicates ]]; then
  echo "Duplicate runtime revision" >&2
  exit 1
fi
pending=()
for file in "${archives[@]}" "${catalogues[@]}"; do
  name="${file##*/}"
  asset="$(jq -c --arg name "${name}" '.[][] | select(.name == $name)' <<<"${assets}")"
  if [[ -z ${asset} ]]; then
    pending+=("${file}")
  elif jq -e '.state == "uploaded"' <<<"${asset}" >/dev/null; then
    verify_asset "${file}"
  elif jq -e '.state == "starter" and .size == 0' <<<"${asset}" >/dev/null; then
    pending+=("${file}")
  else
    echo "Unexpected release asset state for ${name}" >&2
    exit 1
  fi
done

upload_asset() {
  local file="$1" name="${1##*/}" id encoded
  check_release
  # An interrupted upload can reserve a name with a zero-byte starter.
  # Recheck the exact ID before clearing it. Never replace completed assets.
  id="$(jq -r --arg name "${name}" '.[][] | select(.name == $name) | .id' <<<"${assets}")"
  if [[ -n ${id} ]]; then
    gh api "${api}/assets/${id}" | jq -e --arg name "${name}" \
      '.name == $name and .state == "starter" and .size == 0' >/dev/null
    gh api --method DELETE "${api}/assets/${id}"
  fi
  # Upload by release ID. A tag can move between preflight and a retry.
  encoded="$(jq -rn --arg name "${name}" '$name | @uri')"
  curl --fail --silent --show-error --header @- --header 'Content-Type: application/octet-stream' \
    --data-binary "@${file}" "${upload_url}?name=${encoded}" -o /dev/null \
    <<<"Authorization: Bearer ${GH_TOKEN:?}"
  verify_asset "${file}"
}

if [[ ${#pending[@]} -gt 0 ]]; then
  for file in "${pending[@]}"; do
    upload_asset "${file}"
  done
fi

# Compare public bytes, including assets that predated this run.
for file in "${archives[@]}" "${catalogues[@]}"; do
  verify_asset "${file}"
  digest="$(shasum -a 256 "${file}")"
  jq -n --arg name "${file##*/}" --arg digest "sha256:${digest%% *}" \
    '{name: $name, digest: $digest, state: "uploaded"}' >>"${tmp}/expected.json"
done

# Finish with one snapshot of the tag and all pairs. An earlier download
# cannot tell us whether that asset was removed during the later checks.
gh api "${api}/tags/${RELEASE}" | jq -e --argjson id "${release_id}" \
  --argjson count "$((2 * $#))" --slurpfile expected "${tmp}/expected.json" '
    .id == $id and ($expected | length) == $count and
    ($expected - [.assets[] | {name, digest, state}] == [])
  ' >/dev/null || {
  echo "Release or runtime assets changed during publication" >&2
  exit 1
}
