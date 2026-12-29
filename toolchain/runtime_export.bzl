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

"""Export one selected runtime, or build it in the release workspace."""

def _producer_impl(rctx):
    rctx.file("BUILD.bazel", 'alias(name = "export_runtime", actual = {}, visibility = ["//visibility:public"])'.format(
        repr(str(rctx.attr._producer)),
    ))

runtime_producer = repository_rule(
    implementation = _producer_impl,
    attrs = {"_producer": attr.label(default = "//utils:export_runtime")},
    doc = "Release workspace entry point for producing a runtime without first resolving a consumer toolchain.",
)

def _export_impl(ctx):
    executable = ctx.actions.declare_file(ctx.label.name)
    ctx.actions.expand_template(
        template = ctx.file._template,
        output = executable,
        substitutions = {
            "%{archive}": repr(ctx.file.archive.short_path.removeprefix("../")),
            "%{catalogue}": repr(ctx.attr.catalogue),
        },
        is_executable = True,
    )
    return [DefaultInfo(executable = executable, runfiles = ctx.runfiles(files = [ctx.file.archive]))]

runtime_export = rule(
    implementation = _export_impl,
    executable = True,
    attrs = {
        "archive": attr.label(mandatory = True, allow_single_file = True),
        "catalogue": attr.string(mandatory = True),
        "_template": attr.label(default = Label("//toolchain:export_runtime.py.tpl"), allow_single_file = True),
    },
    doc = "Copy an original pinned runtime archive and standalone JSON into the requested directory.",
)
