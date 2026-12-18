# Copyright 2018 The Bazel Authors.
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

"""Repository rule that merges the JSONC distribution data files into a
generated `data.bzl` consumed by `//toolchain/internal:llvm_distributions.bzl`.

Each input is a JSONC file with a flat object whose keys are either:

  * the reserved `_meta` key, holding configuration that is not itself a
    distribution entry (URL templates, archive layout and requirements);
  * an archive identity (filename or release-qualified URL/path) mapping to its
    SHA-256.

Schema:

    {
      // free-form header comments are stripped before parsing
      "_meta": {
        "base_url": {
          // "" is the per-file default, applied to every version whose
          // distributions appear in this file. URLs may contain the
          // `{version}` placeholder, which is substituted at materialization
          // time, and should end with `/` -- the basename is appended
          // directly.
          "": "<url-template>",
          // Explicit per-version override (rare).
          "<version>": "<url-template>"
        }
      },
      "<tarball-basename>": "<sha256>",
      "<release-qualified-url>": "<sha256>",
      ...
    }

The rule strips `//` line comments and `/* ... */` block comments outside of
strings, decodes the result as JSON, merges every input, and emits a
generated `data.bzl` exporting:

    LLVM_DISTRIBUTIONS      # complete archive identity -> sha256
    LLVM_DISTRIBUTION_URLS  # tarball basename -> full download URL
    LLVM_DISTRIBUTION_METADATA  # complete archive identity -> optional profile

URLs are fully expanded at load time: the `""` per-file default and any
explicit per-version override are substituted with `{version}` and joined
with the basename. Full URL/path identities bypass these templates and retain
their distinguishing release directories throughout selection. The
`""` key is scoped to the versions whose distributions appear in that file,
so pre_github's `releases.llvm.org` default does not bleed into 19.x+
versions in github.jsonc.

Inputs are merged in the order they appear in `srcs`; later entries overwrite
earlier ones on key collisions. The standard ordering is `pre_github.jsonc`,
`github_legacy.jsonc`, `github.jsonc`, `extra.jsonc`, so downstream patches
to `extra.jsonc` can replace SHA-256 values from any other file (useful for
pinning a custom build of an existing tarball name).
"""

load(":distribution_metadata.bzl", "catalogue_metadata")

_META_KEY = "_meta"

def _strip_jsonc(text):
    """Strip `//` line comments and `/* ... */` block comments outside strings.

    A small character-by-character scanner -- Starlark has no regex, but the
    state machine is short and the inputs are tiny (a few hundred KB at most).
    """
    out = []
    in_string = False
    escape = False
    i = 0
    n = len(text)
    for _ in range(n + 1):
        if i >= n:
            break
        c = text[i]
        if in_string:
            out.append(c)
            if escape:
                escape = False
            elif c == "\\":
                escape = True
            elif c == "\"":
                in_string = False
            i += 1
            continue
        if c == "\"":
            in_string = True
            out.append(c)
            i += 1
            continue
        if c == "/" and i + 1 < n:
            nxt = text[i + 1]
            if nxt == "/":
                # Skip to end of line (keep the newline so line counts stay sane).
                j = text.find("\n", i)
                i = j if j >= 0 else n
                continue
            if nxt == "*":
                j = text.find("*/", i + 2)
                i = (j + 2) if j >= 0 else n
                continue
        out.append(c)
        i += 1
    return "".join(out)

def _strip_trailing_commas(text):
    """Remove commas that immediately precede a `}` or `]` (with optional
    whitespace between). Starlark's `json.decode` is strict JSON, but JSONC
    and buildifier-formatted JSON both leave trailing commas in place.
    """
    out = []
    in_string = False
    escape = False
    i = 0
    n = len(text)
    for _ in range(n + 1):
        if i >= n:
            break
        c = text[i]
        if in_string:
            out.append(c)
            if escape:
                escape = False
            elif c == "\\":
                escape = True
            elif c == "\"":
                in_string = False
            i += 1
            continue
        if c == "\"":
            in_string = True
            out.append(c)
            i += 1
            continue
        if c == ",":
            j = i + 1
            for _ in range(n - i):
                if j >= n or text[j] not in " \t\n\r":
                    break
                j += 1
            if j < n and (text[j] == "}" or text[j] == "]"):
                # Drop the comma; keep walking from after it.
                i += 1
                continue
        out.append(c)
        i += 1
    return "".join(out)

def load_jsonc(rctx, label):
    path = rctx.path(label)
    raw = rctx.read(path)
    return json.decode(_strip_trailing_commas(_strip_jsonc(raw)))

def _format_dict(name, mapping):
    if not mapping:
        return "{name} = {{}}".format(name = name)
    lines = ["{name} = {{".format(name = name)]
    for key in sorted(mapping.keys()):
        lines.append("    {key}: {value},".format(
            key = repr(key),
            value = repr(mapping[key]),
        ))
    lines.append("}")
    return "\n".join(lines)

def distribution_basename(distribution):
    """Return the download filename; callers retain the original key as identity."""
    return distribution.split("?", 1)[0].split("#", 1)[0].split("/")[-1].split("\\")[-1].replace("%2B", "+")

def archive_stem(identity):
    """Remove compression without discarding release paths or URL parameters."""
    path = identity.split("?", 1)[0].split("#", 1)[0]
    for suffix in [".tar.zst", ".tar.xz", ".tar.gz"]:
        if path.endswith(suffix):
            return path.removesuffix(suffix) + identity[len(path):]
    return identity

def compiler_version(version):
    """Drop an optional fourth numeric package component, retaining LLVM RCs."""
    if not version:
        return version
    release = version.split("-", 1)[0].split("+", 1)[0]
    parts = release.split(".")
    if len(parts) <= 3:
        return version
    if len(parts) != 4 or not all([part.isdigit() for part in parts]):
        fail("LLVM package versions accept at most four numeric release components: '{}'".format(version))
    return ".".join(parts[:3]) + version[len(release):]

def _name_version(name):
    parts = name.split("-")
    for index, part in enumerate(parts):
        components = part.split(".")
        if len(components) in [3, 4] and all([component.isdigit() for component in components]):
            version = part
            token = part
            if len(components) == 3 and index + 1 < len(parts) and parts[index + 1].isdigit():
                version += "." + parts[index + 1]
                token += "-" + parts[index + 1]
                index += 1
            if index + 1 < len(parts) and parts[index + 1].startswith("rc") and parts[index + 1][2:].isdigit():
                version += "-" + parts[index + 1]
                token += "-" + parts[index + 1]
            return version, token
    return None, None

def archive_versions(distribution, version = None):
    """Keep the package version/identity separate from the LLVM compiler version.

    A matching release directory can carry the fourth component when the
    provider omits it from the filename (e.g. llvm-23.1.6-2). URL lookup always
    retains the actual upstream spelling, not a fabricated archive filename.
    """
    basename = distribution_basename(distribution)
    file_version, file_token = _name_version(basename)
    package = version or file_version
    if not package:
        fail("No LLVM version in archive '{}'; set _meta.version explicitly".format(distribution))
    llvm = compiler_version(package)
    url_path = distribution.split("?", 1)[0].split("#", 1)[0]
    url_suffix = distribution[len(url_path):]
    path = url_path.replace("\\", "/").split("/")
    family = list(path)
    if file_token:
        family[-1] = family[-1].replace(file_token, "{version}")
    if len(path) > 1:
        directory_version, directory_token = _name_version(path[-2])
        if directory_version and compiler_version(directory_version) == llvm:
            family[-2] = family[-2].replace(directory_token, "{version}")

            # An explicitly configured fourth component is authoritative.
            if package == llvm:
                package = directory_version
    return struct(llvm = llvm, package = package, family = archive_stem("/".join(family) + url_suffix), filename = basename.replace(file_token, llvm) if file_token else basename)

def archive_version(distribution):
    """Read the compiler version, excluding an optional package revision."""
    version, _ = _name_version(distribution_basename(distribution))
    if not version:
        fail("No LLVM version in archive '{}'; set _meta.version explicitly".format(distribution))
    return compiler_version(version)

def load_distribution_files(rctx, srcs, with_metadata = False):
    """Load and merge distribution JSONC files in declaration order.

    Returns `(distributions, distribution_urls)`. Later files replace earlier
    checksums. A later URL replaces an earlier URL only when the later file
    supplies a covering `_meta.base_url` template. With `with_metadata`, returns
    a third map of expanded profiles. Checksum-only overrides retain profiles.
    """
    distributions = {}
    distribution_urls = {}
    distribution_metadata = {}
    for src in srcs:
        data = load_jsonc(rctx, src)

        # Pull `_meta.base_url` (the `""` default + per-version overrides).
        # Unknown header keys remain ignored for forward compatibility;
        # recognized profile fields are expanded by catalogue_metadata below.
        file_default = None
        file_overrides = {}
        meta = data.get(_META_KEY, {})
        for k, v in meta.get("base_url", {}).items():
            if k == "":
                file_default = v
            else:
                file_overrides[k] = v

        # Process each distribution, computing a full per-basename URL from
        # the applicable template (version-specific override > file default).
        # Distributions without a covering template get no URL entry; if a
        # later file (typically extra.jsonc) overrides this basename's
        # sha256 but not its URL, the URL from the earlier file persists.
        for key, value in data.items():
            if key == _META_KEY:
                continue
            if type(value) != "string":
                fail("catalogue archive checksums must be strings")
            distributions[key] = value
            version = compiler_version(meta["version"]) if "version" in meta else archive_version(key)
            basename = distribution_basename(key)
            metadata = catalogue_metadata(meta, basename, version)
            if metadata:
                distribution_metadata[key] = metadata
            template = file_overrides.get(version, file_default)
            if template != None and key == basename:
                if "{version}" not in template:
                    fail(
                        "base_url template in %s is missing the {version} placeholder: %s" %
                        (str(src), template),
                    )
                distribution_urls[key] = template.format(version = version) + key.replace("+", "%2B")

    if with_metadata:
        return distributions, distribution_urls, distribution_metadata
    return distributions, distribution_urls

def _impl(rctx):
    distributions, distribution_urls, distribution_metadata = load_distribution_files(rctx, rctx.attr.srcs, with_metadata = True)

    header = "\n".join([
        "# Auto-generated by //toolchain/internal:distributions_repo.bzl.",
        "# Do not edit by hand. Sources:",
    ] + ["#   - " + str(src) for src in rctx.attr.srcs]) + "\n\n"

    body = header + _format_dict("LLVM_DISTRIBUTIONS", distributions) + "\n\n" + \
           _format_dict("LLVM_DISTRIBUTION_URLS", distribution_urls) + "\n\n" + \
           _format_dict("LLVM_DISTRIBUTION_METADATA", distribution_metadata) + "\n"

    rctx.file("data.bzl", body)
    rctx.file("BUILD.bazel", "exports_files([\"data.bzl\"])\n")

llvm_distributions_repo = repository_rule(
    implementation = _impl,
    attrs = {
        "srcs": attr.label_list(
            allow_files = [".jsonc"],
            mandatory = True,
            doc = "JSONC distribution data files to merge.",
        ),
    },
    doc = "Merges JSONC distribution data files into a generated data.bzl.",
)
