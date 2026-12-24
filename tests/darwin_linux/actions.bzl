"""Exercise a source-built Darwin tool with declared input/output staging."""

load("@rules_kido//kido:actions.bzl", "darwin_actions")

def _darwin_transition(_settings, _attr):
    return {"//command_line_option:platforms": [str(Label("@rules_kido//platforms:darwin_arm64"))]}

_darwin = transition(implementation = _darwin_transition, inputs = [], outputs = ["//command_line_option:platforms"])

def _generate(ctx):
    runner = darwin_actions.resolve(ctx)
    output = ctx.actions.declare_file(ctx.label.name + ".h")
    args = ctx.actions.args()
    darwin_actions.add_path(runner, args, ctx.file.src)
    darwin_actions.add_path(runner, args, output)
    darwin_actions.run(
        ctx,
        runner = runner,
        executable = ctx.attr.tool[0][DefaultInfo].files_to_run,
        arguments = [args],
        inputs = [ctx.file.src],
        outputs = [output],
        mnemonic = "DarwinGenerate",
    )
    return [DefaultInfo(files = depset([output]))]

darwin_generate = rule(
    implementation = _generate,
    attrs = {
        "src": attr.label(allow_single_file = True, mandatory = True),
        "tool": attr.label(cfg = _darwin, executable = True, mandatory = True),
        "_allowlist_function_transition": attr.label(default = "@bazel_tools//tools/allowlists/function_transition_allowlist"),
    },
    toolchains = [darwin_actions.toolchain_type],
)
