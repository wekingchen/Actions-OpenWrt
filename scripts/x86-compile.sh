#!/usr/bin/env bash
set -eo pipefail
cd openwrt
cache_args=()
[[ ! -f .x86-enable-ccache ]] || cache_args+=(CONFIG_CCACHE=y)
echo -e "$(nproc) thread compile"
# Retry only once, with detailed output for diagnosis.
make "${cache_args[@]}" -j"$(nproc)" || make "${cache_args[@]}" -j1 V=s
# A successful make is not enough: require a non-empty bootable x86 image.
firmware_dir=bin/targets/x86/64
image="$(find "$firmware_dir" -maxdepth 1 -type f -size +0c \
  \( -name '*-combined.img' -o -name '*-combined.img.gz' \
     -o -name '*-combined-efi.img' -o -name '*-combined-efi.img.gz' \) -print -quit)"
if [ -z "$image" ]; then
  echo "::error::No non-empty combined x86 firmware image was generated."
  exit 1
fi
echo "Verified firmware image: $image"
echo "status=success" >> $GITHUB_OUTPUT
sed -n -E 's/^CONFIG_TARGET.*DEVICE_(.*)=y$/\1/p' .config > DEVICE_NAME
[ -s DEVICE_NAME ] && echo "DEVICE_NAME=_$(cat DEVICE_NAME)" >> $GITHUB_ENV
echo "FILE_DATE=_$(date +"%Y%m%d%H%M")" >> $GITHUB_ENV
