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

"""Expose configuration-level feature requests without activating C++ machinery."""

def _requested_feature_impl(ctx):
    active = [feature for feature in ctx.features if feature not in ctx.disabled_features]
    enabled = ctx.attr.feature_name in active and not any([feature in active for feature in ctx.attr.incompatible_features])
    return [config_common.FeatureFlagInfo(value = "enabled" if enabled else "disabled")]

requested_feature = rule(
    implementation = _requested_feature_impl,
    attrs = {
        "feature_name": attr.string(mandatory = True),
        "incompatible_features": attr.string_list(),
    },
)
