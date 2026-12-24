#!/usr/bin/env bash
set -euo pipefail
cd openwrt
cache_args=()
[[ ! -f .x86-enable-ccache ]] || cache_args+=(CONFIG_CCACHE=y)
log="$RUNNER_TEMP/openwrt-x86-download.log"
# LEDE's aggregate download target can mask an earlier submake failure.
# Check both the exit status and explicit failure messages.
if ! make "${cache_args[@]}" download -j8 V=s 2>&1 | tee "$log"; then
  echo "::error::Source download failed; firmware compilation was not started."
  exit 1
fi
if grep -E '^[[:space:]]*ERROR: .* failed to build\.|^make(\[[0-9]+\])?: \*\*\*|^make .*: build failed\.' "$log"; then
  echo "::error::Source download reported a failed target despite a successful exit status."
  exit 1
fi
echo "Source download completed without reported build errors."
