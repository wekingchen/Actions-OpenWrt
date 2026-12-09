#!/usr/bin/env bash
# Run from the OpenWrt source root, after make defconfig and make download.
set -euo pipefail

if ! grep -Eq '^CONFIG_PACKAGE_tuic-client=[ym]$' .config; then
    echo 'TUIC client not selected; skipping TUIC source preflight.'
    exit 0
fi
recipe=feeds/helloworld/tuic-client/Makefile
patch_dir=feeds/helloworld/tuic-client/patches
if [[ ! -f "$recipe" ]]; then
    echo '::error::Selected TUIC client recipe is missing.'
    exit 1
fi
version=$(sed -n 's/^PKG_VERSION:=[[:space:]]*//p' "$recipe")
hash=$(sed -n 's/^PKG_HASH:=[[:space:]]*//p' "$recipe")
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$hash" =~ ^[0-9a-f]{64}$ ]] ||
   ! grep -Fxq 'PKG_SOURCE:=$(PKG_NAME)-$(PKG_VERSION).tar.gz' "$recipe"; then
    echo '::notice::TUIC recipe format changed; review the source preflight for this version.'
    exit 0
fi
archive="dl/tuic-client-${version}.tar.gz"
printf '%s  %s\n' "$hash" "$archive" | sha256sum -c -
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
tar -xzf "$archive" -C "$scratch" --strip-components=1

# 2.1.0 moved the client into crates/ and already removed the old feature gate.
# Only drop the exact obsolete upstream patch, never an updated patch or version.
obsolete="$patch_dir/001-Fix-rust-stable-build.patch"
if [[ "$version" == 2.1.0 && -f "$obsolete" ]] &&
   [[ $(git hash-object "$obsolete") == 91495ff2019a719f1f6d78b0ff2059b9a553a681 ]]; then
    if [[ -e "$scratch/tuic-client/src/main.rs" || ! -f "$scratch/crates/tuic-client/src/main.rs" ]] ||
       grep -Eq '^[[:space:]]*#!\[feature\([^]]*\bip\b' "$scratch/crates/tuic-client/src/main.rs"; then
        echo '::error::TUIC source does not match the expected obsolete-patch condition.'
        exit 1
    fi
    rm -- "$obsolete"
    echo 'Removed obsolete TUIC 2.1.0 stable-Rust patch (exact blob matched).'
fi

# Apply any remaining patches in order to a disposable source tree; no build output is changed.
if [[ -d "$patch_dir" ]] && [[ -n $(find "$patch_dir" -maxdepth 1 -type f -name '*.patch' -print -quit) ]]; then
    sh scripts/patch-kernel.sh "$scratch" "$PWD/$patch_dir" '*.patch'
fi
echo "TUIC ${version} source checksum and patch preflight passed."
