#!/usr/bin/env bash
# Run from the prepared OpenWrt root. Only compiler cache data is shared.
set -euo pipefail
case "${1:?mode}" in
configure)
  make defconfig
  tmp_free=$(df -PB1 "$RUNNER_TEMP" | awk 'END{print $4}')
  if ((tmp_free < 4500000000)); then
    echo "::warning::Insufficient archive scratch space; skip cache transfer."
    test "${BENCH_LANE:-}" = '' || exit 1
    exit 0
  fi
  # Keep Kconfig and all firmware options identical. Pass the native LEDE make
  # switch via recursive make (tools/Makefile and rules.mk) only for this job.
  touch .x86-enable-ccache
  # Hash filesystem content (including patches), not mtimes or the caller repo SHA alone.
  canon() { LC_ALL=C tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --exclude-vcs -cf - "$@" | sha256sum | cut -d' ' -f1; }
  abi=$({
    printf '%s\n' "$RUNNER_OS" "$RUNNER_ARCH" "${ImageOS:?}" "${ImageVersion:?}"
    dpkg-query -W -f='${binary:Package}=${Version}\n' | LC_ALL=C sort
    gcc -dumpmachine; gcc -dumpfullversion; ld --version
    canon tools toolchain include rules.mk config target/linux/generic target/linux/x86
    grep '^CONFIG_' .config | grep -v '^CONFIG_PACKAGE_' | LC_ALL=C sort
  } | sha256sum | cut -d' ' -f1)
  if [[ -n ${BENCH_LANE:-} ]]; then
    src=$(sha256sum .config "$GITHUB_WORKSPACE/evidence/snapshot" | sha256sum | cut -d' ' -f1)
  else
    src=$(canon package feeds .config)
  fi
  scope="x86-cc-v1-$abi-"
  if [[ -n ${BENCH_LANE:-} ]]; then
    scope="x86-ab-v1-${GITHUB_RUN_ID:?}-$abi-"
  fi
  {
    echo "enabled=true"
    echo "prefix=$scope"
    echo "key=$scope$src"
  } >> "$GITHUB_OUTPUT"
  printf '%s\n' "$abi $src" > .cache-fingerprint
  ;;
stats)
  cc=staging_dir/host/bin/ccache
  test -x "$cc"
  export CCACHE_DIR="$PWD/.ccache"
  "$cc" --show-stats
  "$cc" --print-stats > "$GITHUB_WORKSPACE/ccache-stats.tsv"
  "$cc" --zero-stats
  ;;
*) exit 2 ;;
esac
