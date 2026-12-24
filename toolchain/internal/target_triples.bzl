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

"""Validation and ABI interpretation of explicitly configured target triples."""

_GNU_ENVIRONMENTS = [
    "gnu",
    "gnuabin32",
    "gnuabi64",
    "gnueabi",
    "gnueabihf",
    "gnueabit64",
    "gnueabihft64",
    "gnuf32",
    "gnuf64",
    "gnusf",
    "gnux32",
    "gnu_ilp32",
    "gnut64",
]

_MUSL_ENVIRONMENTS = [
    "musl",
    "muslabin32",
    "muslabi64",
    "musleabi",
    "musleabihf",
    "muslf32",
    "muslsf",
    "muslx32",
]

LINUX_TARGET_ENVIRONMENTS = _GNU_ENVIRONMENTS + _MUSL_ENVIRONMENTS

_ARCH_ALIASES = {
    "x86_64": ["x86_64", "amd64"],
    "aarch64": ["aarch64", "arm64"],
    "armv7": ["armv7", "armv7a"],
}

def target_triple_error(target_pair, triple):
    """Return an actionable error, or an empty string for a supported triple.

    Linux overrides use arch-vendor-linux-environment[-elf]. Requiring an
    explicit vendor avoids ambiguous component interpretation; arbitrary safe
    vendor names are allowed. Other supported OSes keep their customary forms,
    including the two-component wasm32-wasip1 spelling.
    """
    if not target_pair:
        return "target_system_name has an empty key; expected a target OS/arch pair"
    prefix = "target_system_name for {}: ".format(target_pair)
    if not triple:
        return prefix + "expected a nonempty target triple"
    if any([c not in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-" for c in triple.elems()]):
        return prefix + "invalid character in target triple " + repr(triple)
    parts = triple.split("-")
    if len(parts) < 2 or len(parts) > 5 or not all(parts):
        return prefix + "malformed target triple " + repr(triple)

    pair = target_pair.split("-", 1)
    target_os, target_arch = pair if len(pair) == 2 else ("none", target_pair)
    if parts[0] not in _ARCH_ALIASES.get(target_arch, [target_arch]):
        return prefix + "architecture {} does not match {}".format(repr(parts[0]), target_arch)

    if target_os == "linux":
        if len(parts) not in [4, 5] or parts[2] != "linux":
            return prefix + "expected arch-vendor-linux-environment[-elf]"
        if parts[3] not in LINUX_TARGET_ENVIRONMENTS:
            return prefix + "unsupported Linux environment {}; expected a GNU or musl ABI".format(repr(parts[3]))
        if len(parts) == 5 and parts[4] != "elf":
            return prefix + "unsupported Linux object format {}; expected elf".format(repr(parts[4]))
    elif target_os == "darwin":
        if len(parts) < 3 or not (parts[2].startswith("darwin") or parts[2].startswith("macosx")):
            return prefix + "expected a Darwin or macosx target OS"
    elif target_os == "wasip1":
        target_system = parts[1] if len(parts) == 2 else parts[2]
        if target_system not in ["wasi", "wasip1"]:
            return prefix + "expected a WASI Preview 1 target OS"
    elif target_os == "none":
        if len(parts) < 3 or parts[2] not in ["none", "unknown"]:
            return prefix + "expected a none or unknown target OS"
    return ""

def target_environment_from_triple(triple):
    """Return the supported Linux ABI environment, not the vendor/ELF suffix."""
    parts = triple.split("-")
    if len(parts) >= 4 and parts[2] == "linux" and parts[3] in LINUX_TARGET_ENVIRONMENTS:
        return parts[3]
    return ""

def target_libc_from_triple(triple):
    """Interpret Linux's environment component, never its vendor or ELF suffix."""
    environment = target_environment_from_triple(triple)
    if environment in _MUSL_ENVIRONMENTS:
        return "musl"
    if environment in _GNU_ENVIRONMENTS:
        return "glibc"
    return ""

def target_sysroot_tuple(triple):
    """Drop a Linux vendor/object format for GCC header discovery, not templates."""
    parts = triple.split("-")
    if len(parts) >= 4 and parts[2] == "linux":
        return "{}-linux-{}".format(parts[0], parts[3])
    return triple

def select_target_stdlib(stdlib, exec_os, exec_arch, target_os, target_arch, exec_root = "", target_root = ""):
    """Keep separate target libc++; sharing the exec root retains the fallback."""
    is_cross = exec_os != target_os or exec_arch != target_arch

    # Darwin's libc++ comes from the target SDK, not the execution compiler's
    # bundled host libraries. This also applies when Clang executes on Linux.
    is_darwin = target_os == "darwin"
    has_target_runtime = target_root and target_root != exec_root
    if stdlib == "builtin-libc++" and is_cross and not is_darwin and not has_target_runtime:
        return "stdc++"
    return stdlib
