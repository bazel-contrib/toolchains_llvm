#!/usr/bin/env bash
# Test-fixture policy only: old packaged LLD cannot parse SDK 27's arm64e.x1.
# Keep the packaged-linker path unchanged when the SDK does not require this.
native_sdk_requires_linker_override() {
  [[ -f "$1/usr/lib/libSystem.tbd" ]] && grep -Fq 'arm64e.x1' "$1/usr/lib/libSystem.tbd"
}
