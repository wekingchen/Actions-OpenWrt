#!/usr/bin/env bash
# Run from the prepared OpenWrt root. Only compiler cache data is shared.
set -euo pipefail
fp=.x86-cache-fingerprint
packages() {
  # Keep all dpkg package/version records, including libc and multilib.
  dpkg-query -W -f='${binary:Package}=${Version}\n' | LC_ALL=C sort
}
canon() {
  LC_ALL=C tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner \
    --exclude-vcs -cf - "$@" | sha256sum | cut -d' ' -f1
}
digest() { sha256sum "$1" | cut -d' ' -f1; }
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
  mkdir -p "$fp"
  printf '%s\n' "$RUNNER_OS" "$RUNNER_ARCH" "${ImageOS:?}" "${ImageVersion:?}" > "$fp/runner-image.txt"
  packages > "$fp/host-packages.txt"
  {
    gcc -dumpmachine
    gcc -dumpfullversion
    ld --version
    # Also detect a change to compiler/linker alternatives despite equal
    # installed package versions. Paths and bytes are recorded without mtimes.
    for tool in gcc g++ ld as; do
      printf '%s ' "$tool"
      digest "$(readlink -f "$(command -v "$tool")")"
    done
  } > "$fp/host-tools.txt"
  canon tools toolchain include rules.mk config target/linux/generic target/linux/x86 \
    > "$fp/toolchain-source.sha256"
  grep '^CONFIG_' .config | grep -v '^CONFIG_PACKAGE_' | LC_ALL=C sort | sha256sum | cut -d' ' -f1 \
    > "$fp/nonpackage-config.sha256"
  (
    cd "$fp"
    sha256sum runner-image.txt host-packages.txt host-tools.txt toolchain-source.sha256 \
      nonpackage-config.sha256 > components.sha256
  )
  abi=$(digest "$fp/components.sha256")
  if [[ -n ${BENCH_LANE:-} ]]; then
    printf '%s\n' "$(digest .config)" "$(cat "$GITHUB_WORKSPACE/evidence/snapshot")" \
      > "$fp/source-components.txt"
    src=$(digest "$fp/source-components.txt")
  else
    src=$(canon package feeds .config)
  fi
  scope="x86-cc-v2-$abi-"
  if [[ -n ${BENCH_LANE:-} ]]; then
    scope="x86-ab-v2-${GITHUB_RUN_ID:?}-$abi-"
  fi
  {
    echo "enabled=true"
    echo "prefix=$scope"
    echo "key=$scope$src"
  } >> "$GITHUB_OUTPUT"
  printf '%s\n' "$abi $src" > .cache-fingerprint
  echo "ABI fingerprint $abi, full source fingerprint $src"
  cat "$fp/components.sha256"
  ;;
accept-restore)
  # Called only in production after an attempted optional transfer. Never trust
  # a partially extracted directory if the action omitted the matched key.
  [[ -z ${BENCH_LANE:-} && -d "${GITHUB_WORKSPACE:?}/openwrt" && "$PWD" -ef "$GITHUB_WORKSPACE/openwrt" ]]
  [[ -f .x86-enable-ccache && -n ${CACHE_PREFIX:?} ]]
  if [[ ${RESTORE_OUTCOME:-} == success && -z ${MATCHED_KEY:-} && ! -e .ccache && ! -L .ccache ]]; then
    echo "Cold cache miss: collect new objects during this build."
  elif [[ ${RESTORE_OUTCOME:-} == success && -n ${MATCHED_KEY:-} && "$MATCHED_KEY" == "$CACHE_PREFIX"* && -d .ccache && ! -L .ccache && -n "$(find .ccache -type f -print -quit)" ]]; then
    echo "Restored compatible compiler cache."
  else
    echo "::warning::Cache could not be verified; disabling it for this build."
    rm -f -- ./.x86-enable-ccache
    printf 'CCACHE_DISABLE=1\n' >> "${GITHUB_ENV:?}"
    # This is the only cache path saved by this workflow. Do not follow
    # symlinks or delete the user's workspace/build tree. It is now unused.
    rm -rf -- ./.ccache || echo "::warning::Could not remove unused partial cache."
    echo "usable=false" >> "${GITHUB_OUTPUT:?}"
    exit 0
  fi
  echo "usable=true" >> "${GITHUB_OUTPUT:?}"
  ;;
stats)
  cc=staging_dir/host/bin/ccache
  test -x "$cc"
  if [[ -n ${BENCH_LANE:-} ]]; then
    # A long build must not silently cross a second host-package update.
    diff -u "$fp/host-packages.txt" <(packages)
  fi
  export CCACHE_DIR="$PWD/.ccache"
  "$cc" --show-stats
  "$cc" --print-stats > "$GITHUB_WORKSPACE/ccache-stats.tsv"
  "$cc" --zero-stats
  ;;
*) exit 2 ;;
esac
