#!/usr/bin/env bash
# Benchmark diagnostics only. Never archive the build tree or publish firmware.
set -euo pipefail
export LC_ALL=C

sample() {
  {
    printf '\n=== x86 A/B %s UTC ===\n' "$(date -u +%FT%TZ)"
    df -Pk "$GITHUB_WORKSPACE/openwrt" "$RUNNER_TEMP"
    df -Pi "$GITHUB_WORKSPACE/openwrt" "$RUNNER_TEMP"
    grep -E '^(MemAvailable|SwapTotal|SwapFree):' /proc/meminfo || :
    for f in /proc/loadavg /proc/pressure/{cpu,io,memory} /sys/fs/cgroup/memory.events; do
      if [[ -r "$f" ]]; then printf '%s: ' "$f"; tr '\n' ' ' < "$f"; echo; fi
    done
    local cc="$GITHUB_WORKSPACE/openwrt/staging_dir/host/bin/ccache"
    if [[ -x "$cc" ]]; then
      CCACHE_DIR="$GITHUB_WORKSPACE/openwrt/.ccache" "$cc" --print-stats 2>/dev/null |
        awk '$1 ~ /^(direct_cache_hit|preprocessed_cache_hit|cache_miss|cache_size_kibibyte)$/ { print }' || :
    fi
  } | tee -a "$GITHUB_WORKSPACE/evidence/resources.log"
}
case "${1:-}" in
  sample) sample ;;
  build)
    # Keep enough of the 6h hosted job for diagnostics even on a slow runner.
    # The clock starts at job setup, not after download. Never treat timeout as
    # a completed build; never seed a warm lane from a partial cold build.
    now=$(date +%s)
    remaining=$(( $(cat "$RUNNER_TEMP/x86-ab-start") + 330 * 60 - now ))
    if (( remaining <= 0 )); then echo "::error::No compile budget left"; exit 1; fi
    echo "Full-build time budget: ${remaining}s"
    sample
    (
      tick=''
      trap '[[ -z "$tick" ]] || kill "$tick" 2>/dev/null || :; exit 0' TERM
      while :; do sleep 300 & tick=$!; wait "$tick" || exit 0; sample || :; done
    ) &
    observer=$!
    finish() { kill "$observer" 2>/dev/null || :; wait "$observer" 2>/dev/null || :; sample || :; }
    trap finish EXIT
    # Keep streamed make output at GitHub (including the first failure and
    # whether the original -j1 retry ran); don't spool verbose output to disk.
    rc=0
    timeout --verbose --kill-after=30s "${remaining}s" bash -x scripts/x86-compile.sh || rc=$?
    echo "$rc" > "$GITHUB_WORKSPACE/evidence/compile-exit"
    if (( rc != 0 )); then
      echo "::error::Full firmware build exited $rc (124 indicates our evidence deadline)."
      exit "$rc"
    fi
    ;;
  *) echo "usage: $0 sample|build" >&2; exit 2 ;;
esac
