"""LLVM extension for use with bzlmod"""

load("@bazel_features//:features.bzl", "bazel_features")
load("@toolchains_llvm//toolchain:rules.bzl", "llvm_feature_override", "llvm_toolchain")
load(
    "@toolchains_llvm//toolchain/internal:repo.bzl",
    _llvm_config_attrs = "llvm_config_attrs",
    _llvm_repo_attrs = "llvm_repo_attrs",
)
load(
    "//toolchain/internal:common.bzl",
    _is_absolute_path = "is_absolute_path",
)
load("//toolchain/internal:runtime_distributions.bzl", "sanitizer_catalogs")
load("//toolchain/internal:runtime_selection.bzl", "resolve_source")

def _root_dict(roots, cls, name, strip_target):
    res = {}
    for root in roots:
        targets = list(root.targets)
        if not targets:
            targets = [""]
        for target in targets:
            if res.get(target):
                fail("duplicate target '%s' found for %s with name '%s'" % (target, cls, name))
            path = getattr(root, "path", "")
            if bool(path) == bool(root.label):
                fail("target '%s' for %s with name '%s' must have either path or label, but not both" % (target, cls, name))
            if path:
                if not _is_absolute_path(path):
                    fail("target '%s' for %s with name '%s' must have an absolute path value" % (target, cls, name))
                res.update([(target, path)])
                continue
            label_str = str(root.label)
            if strip_target:
                label_str = label_str.split(":")[0]
            res.update([(target, label_str)])

    return res

def _constraint_dict(tags, name):
    constraints = {}

    # Gather all the additional constraints for each target
    for tag in tags:
        targets = list(tag.targets)
        if not targets:
            targets = [""]
        for target in targets:
            constraints_for_target = constraints.setdefault(target, [])
            constraints_for_target.extend([str(c) for c in tag.constraints])

    return constraints

def _llvm_impl_(module_ctx):
    for mod in module_ctx.modules:
        if not mod.is_root:
            fail("Only the root module can use the 'llvm' extension")
        toolchain_names = []
        for toolchain_attr in mod.tags.toolchain:
            name = toolchain_attr.name
            toolchain_names.append(name)
            attrs = {
                key: getattr(toolchain_attr, key)
                for key in dir(toolchain_attr)
                if not key.startswith("_")
            }
            attrs["toolchain_roots"] = _root_dict([root for root in mod.tags.toolchain_root if root.name == name], "toolchain_root", name, True)
            attrs["target_toolchain_roots"] = _root_dict([root for root in mod.tags.target_toolchain_root if root.name == name], "target_toolchain_root", name, True)
            attrs["libc_overlay"] = _root_dict([tag for tag in mod.tags.libc_overlay if tag.name == name], "libc_overlay", name, False)
            attrs["sysroot"] = _root_dict([sysroot for sysroot in mod.tags.sysroot if sysroot.name == name], "sysroot", name, False)
            attrs["extra_compiler_files_dict"] = _root_dict([tag for tag in mod.tags.extra_compiler_files if tag.name == name], "extra_compiler_files", name, False)
            attrs["extra_linker_files_dict"] = _root_dict([tag for tag in mod.tags.extra_linker_files if tag.name == name], "extra_linker_files", name, False)
            attrs["extra_exec_compatible_with"] = _constraint_dict(
                [tag for tag in mod.tags.extra_exec_compatible_with if tag.name == name],
                name,
            )
            attrs["extra_target_compatible_with"] = _constraint_dict(
                [tag for tag in mod.tags.extra_target_compatible_with if tag.name == name],
                name,
            )

            variants = []
            musl = []
            for tag in mod.tags.feature_override:
                if tag.name == name:
                    variant = _feature_override(tag)
                    variants.append(variant)
                    if tag.musl_version:
                        if tag.sysroot or tag.runtime_catalog or tag.runtime_variant or tag.target_system_name or tag.llvm_version or tag.llvm_versions:
                            fail("musl_version inherits the compiler and selects its own runtime, sysroot and triple")
                        musl.append((variant, tag.musl_version))
            resolve_source(module_ctx, attrs, musl)
            attrs["feature_overrides"] = variants

            # Resolve labels during registration. Each runtime archive stays
            # lazy until its target and sanitizer are selected by Bazel.
            for profile in sanitizer_catalogs(module_ctx, attrs["runtime_catalog"], attrs["runtime_variant"]):
                attrs["feature_overrides"].append(llvm_feature_override(
                    features = profile.features,
                    targets = profile.targets,
                    runtime_catalog = profile.catalog,
                    catalogue_profile = profile.profile,
                ))

            llvm_toolchain(
                **attrs
            )

        # Check that every defined toolchain_root or sysroot has a corresponding toolchain.
        for root in mod.tags.toolchain_root:
            if root.name not in toolchain_names:
                fail("toolchain_root '%s' does not have a corresponding toolchain" % root.name)
        for root in mod.tags.target_toolchain_root:
            if root.name not in toolchain_names:
                fail("target_toolchain_root '%s' does not have a corresponding toolchain" % root.name)
        for tag in mod.tags.libc_overlay:
            if tag.name not in toolchain_names:
                fail("libc_overlay '%s' does not have a corresponding toolchain" % tag.name)
        for root in mod.tags.sysroot:
            if root.name not in toolchain_names:
                fail("sysroot '%s' does not have a corresponding toolchain" % root.name)
        for tag in mod.tags.extra_compiler_files:
            if tag.name not in toolchain_names:
                fail("extra_compiler_files '%s' does not have a corresponding toolchain" % tag.name)
        for tag in mod.tags.extra_linker_files:
            if tag.name not in toolchain_names:
                fail("extra_linker_files '%s' does not have a corresponding toolchain" % tag.name)
        for tag in mod.tags.feature_override:
            if tag.name not in toolchain_names:
                fail("feature_override '%s' does not have a corresponding toolchain" % tag.name)

    if bazel_features.external_deps.extension_metadata_has_reproducible:
        return module_ctx.extension_metadata(reproducible = True)
    else:
        return None

_attrs = {
    "name": attr.string(doc = """\
        Base name for the generated repositories, allowing more than one LLVM toolchain to be registered.
    """, default = "llvm_toolchain"),
}
_attrs.update(_llvm_config_attrs)
_attrs.update(_llvm_repo_attrs)

_attrs.pop("darwin_runtime_catalog")
_attrs.pop("catalogue_profile")
_attrs.update({
    "llvm_source": attr.string(default = "llvm", values = ["llvm", "prefer-hermetic", "hermetic"], doc = "Select an LLVM distribution family before resolving compiler versions."),
    "llvm_sources": attr.string_dict(doc = "Execution-platform overrides for llvm_source, with an optional empty-key fallback."),
    "glibc_version": attr.string(doc = "Required Linux glibc deployment baseline. Omit to prefer 2.28 and allow official LLVM fallback with prefer-hermetic."),
    "musl_version": attr.string(doc = "Select the matching Linux musl runtime, triple and C sysroot."),
    "extra_runtime_catalogs": attr.label_list(doc = "Additional verified base runtime catalogues for automatic selection."),
})
_attrs.pop("toolchain_roots", None)
_attrs.pop("target_toolchain_roots", None)
_attrs.pop("libc_overlay", None)
_attrs.pop("sysroot", None)
_attrs.pop("extra_compiler_files_dict", None)
_attrs.pop("extra_linker_files_dict", None)
_attrs.pop("feature_condition", None)
_attrs.pop("feature_variants", None)
_attrs.pop("feature_base_llvm", None)
_attrs.pop("distribution_metadata", None)
_attrs.pop("catalogue_runtime_roots", None)
_attrs.pop("catalogue_runtime_exports", None)
_attrs.pop("catalogue_glibc_roots", None)
_attrs.pop("catalogue_musl_sysroot", None)

# Tags cannot distinguish an omitted value from an explicitly supplied schema
# default. `reset` clears inherited values in that case; nondefault settings
# are ordinary typed toolchain attributes (including label-valued attributes).
_NONEMPTY_DEFAULTS = {
    "distribution": "auto",
    "use_builtin_llvm_distributions": True,
    "use_builtin_linker_distributions": True,
}

def _feature_override(tag):
    settings = {}
    for key in _override_attrs:
        if key in ["name", "features", "targets", "reset", "musl_version"] or key.startswith("_"):
            continue
        value = getattr(tag, key)
        if (key in _NONEMPTY_DEFAULTS and value != _NONEMPTY_DEFAULTS[key]) or (key not in _NONEMPTY_DEFAULTS and value):
            settings[key] = value
    return llvm_feature_override(features = tag.features, targets = tag.targets, reset = tag.reset, **settings)

_override_attrs = {key: value for key, value in _llvm_config_attrs.items() if not key.startswith("_") and key not in ["feature_condition", "feature_variants", "feature_base_llvm", "distribution_metadata", "catalogue_runtime_roots", "catalogue_runtime_exports", "catalogue_glibc_roots", "catalogue_musl_sysroot"]}
_override_attrs.update(_llvm_repo_attrs)
_override_attrs.pop("darwin_runtime_catalog")
_override_attrs.pop("catalogue_profile")
_override_attrs["musl_version"] = _attrs["musl_version"]
_override_attrs.update({
    "name": _attrs["name"],
    "features": attr.string_list(doc = "Required build features; '-name' requires a feature to be absent or disabled. All conditions must match."),
    "targets": attr.string_list(),
    "reset": attr.string_list(),
})

llvm = module_extension(
    arch_dependent = True,
    os_dependent = True,
    implementation = _llvm_impl_,
    tag_classes = {
        "feature_override": tag_class(
            doc = "Override any toolchain settings when all signed feature conditions match the build configuration. Reset inherited attributes with reset.",
            attrs = _override_attrs,
        ),
        "toolchain": tag_class(
            attrs = _attrs,
        ),
        "toolchain_root": tag_class(
            doc = """\
Selects the LLVM distribution (the "toolchain root") used for the build's
*exec* configuration, i.e. the clang/lld binaries that actually run.

This tag supplies the toolchain's execution-root map. Specify the root with
exactly one of `label` or `path`:

- `label`: a label whose *package* is the toolchain root. The label target
  itself is not used; only its package path is read (e.g.
  `@llvm_toolchain_llvm//:BUILD`). Use this for a toolchain vendored into a
  Bazel repository, laid out like `@toolchains_llvm//toolchain:BUILD.llvm_repo`.
- `path`: an absolute path to a system install of LLVM. Setting a `path`
  configures the toolchain to use absolute paths.

Use the `targets` attribute to scope a root to specific host OS/arch pairs;
an empty `targets` list applies to all. Emit one tag per distinct root.
""",
            attrs = {
                "name": attr.string(doc = "Must match the `name` of the corresponding `toolchain` tag.", default = "llvm_toolchain"),
                "targets": attr.string_list(doc = "Host OS/arch pairs this root applies to (e.g. `linux-x86_64`); an empty list applies to all."),
                "label": attr.label(doc = "Label whose package path is the toolchain root package. Mutually exclusive with `path`."),
                "path": attr.string(doc = "Absolute path to a system LLVM distribution to use as the toolchain root. Mutually exclusive with `label`."),
            },
        ),
        "target_toolchain_root": tag_class(
            doc = """\
Selects the LLVM distribution (the "toolchain root") used for the build's
*target* configuration when cross-compiling, i.e. the libraries and headers
that get linked into the produced binaries.

This is the per-target counterpart of the `toolchain_root` tag.
When unset for a given target, the toolchain falls
back to the (exec) `toolchain_root`, which is the common single-distribution
case. Set this when the target needs a different LLVM distribution than the
exec tools, e.g. a target-arch build of libc++/compiler-rt.

Specify exactly one of `label` (the package holding a `BUILD.llvm_repo`-style
layout) and `path` (an absolute installation path). Absolute target roots require
an absolute execution root too. Use `targets` to scope to specific target OS/arch
pairs; an empty list applies to all.
""",
            attrs = {
                "name": attr.string(doc = "Must match the `name` of the corresponding `toolchain` tag.", default = "llvm_toolchain"),
                "targets": attr.string_list(doc = "Target OS/arch pairs this root applies to (e.g. `linux-aarch64`); an empty list applies to all."),
                "label": attr.label(doc = "Label whose package path is the target toolchain root package. Mutually exclusive with `path`."),
                "path": attr.string(doc = "Absolute target LLVM root. Requires an absolute execution root. Mutually exclusive with `label`."),
            },
        ),
        "libc_overlay": tag_class(
            doc = "Link an LLVM libc overlay archive before the system math and C libraries.",
            attrs = {
                "name": attr.string(default = "llvm_toolchain"),
                "targets": attr.string_list(mandatory = True, allow_empty = False, doc = "Explicit Linux targets for this archive (linux-x86_64 or linux-aarch64)."),
                "label": attr.label(mandatory = True, doc = "Single file containing the target's libllvmlibc.a."),
            },
        ),
        "sysroot": tag_class(
            attrs = {
                "name": attr.string(doc = "Same name as the toolchain tag.", default = "llvm_toolchain"),
                "targets": attr.string_list(doc = "Specific targets, if any; empty list means this applies to all."),
                "label": attr.label(doc = "Label containing the files with its package path as the sysroot path."),
                "path": attr.string(doc = "Absolute path to the sysroot."),
            },
        ),
        "extra_compiler_files": tag_class(
            attrs = {
                "name": attr.string(doc = "Same name as the toolchain tag.", default = "llvm_toolchain"),
                "targets": attr.string_list(doc = "Specific targets, if any; empty list means this applies to all."),
                "label": attr.label(doc = "Label containing files to be made available in the sandbox for compile actions."),
            },
        ),
        "extra_linker_files": tag_class(
            attrs = {
                "name": attr.string(doc = "Same name as the toolchain tag.", default = "llvm_toolchain"),
                "targets": attr.string_list(doc = "Specific targets, if any; empty list means this applies to all."),
                "label": attr.label(doc = "Label containing files to be made available in the sandbox for link actions."),
            },
        ),
        "extra_exec_compatible_with": tag_class(
            attrs = {
                "name": attr.string(doc = "Same name as the toolchain tag.", default = "llvm_toolchain"),
                "targets": attr.string_list(doc = "Specific targets, if any; empty list means this applies to all."),
                "constraints": attr.label_list(doc = "List of extra constraints to add to exec_compatible_with for the generated toolchains."),
            },
        ),
        "extra_target_compatible_with": tag_class(
            attrs = {
                "name": attr.string(doc = "Same name as the toolchain tag.", default = "llvm_toolchain"),
                "targets": attr.string_list(doc = "Specific targets, if any; empty list means this applies to all."),
                "constraints": attr.label_list(doc = "List of extra constraints to add to target_compatible_with for the generated toolchains."),
            },
        ),
    },
)

testing = struct(root_dict = _root_dict)
