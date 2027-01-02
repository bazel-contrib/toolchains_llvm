"""Stamp the source-built Kido CLI with its pinned Go module version."""

def _kido_version_patch_impl(ctx):
    # Accept both single-line and grouped requirements from go mod tidy.
    versions = []
    for line in ctx.read(ctx.attr.go_mod).splitlines():
        requirement = line.partition("//")[0].strip().removeprefix("require ")
        if requirement.startswith("github.com/kido-sh/kido v"):
            versions.append(requirement.removeprefix("github.com/kido-sh/kido v"))
    if len(versions) != 1 or not versions[0]:
        fail("Expected one Kido version in {}".format(ctx.attr.go_mod))

    ctx.file("BUILD.bazel", 'exports_files(["kido_source_version.patch"])\n')
    ctx.template(
        "kido_source_version.patch",
        ctx.attr._template,
        {"{KIDO_VERSION}": versions[0]},
        executable = False,
    )

kido_version_patch = repository_rule(
    implementation = _kido_version_patch_impl,
    attrs = {
        "go_mod": attr.label(default = "//:go.mod", allow_single_file = True),
        "_template": attr.label(default = "//patches:kido_source_version.patch.tpl", allow_single_file = True),
    },
)
