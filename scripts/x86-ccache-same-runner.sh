#!/usr/bin/env bash
# Run only after the full warm build's evidence was recorded. Never save this cache.
set -euo pipefail
cd "${GITHUB_WORKSPACE:?}/openwrt"
out="$GITHUB_WORKSPACE/evidence/paired-busybox"
mkdir "$out"
cc=$PWD/staging_dir/host/bin/ccache
test -x "$cc"
test -f package/utils/busybox/Makefile
# Empty private cache in the build volume, distinct from the full-build cache.
cache=$(mktemp -d "$PWD/.paired-busybox-XXXXXXXX")
export CCACHE_DIR="$cache"
export SOURCE_DATE_EPOCH=$(cat version.date)
[[ "$SOURCE_DATE_EPOCH" =~ ^[0-9]+$ ]]
export KBUILD_BUILD_TIMESTAMP="$(LC_ALL=C date -u -d "@$SOURCE_DATE_EPOCH")"
export KCONFIG_NOTIMESTAMP=1
args=("CONFIG_CCACHE=y" "CONFIG_CCACHE_DIR=$cache" "-j$(nproc)")
printf 'target=package/utils/busybox/compile\nthreads=%s\ncache=isolated\nepoch=%s\n' "$(nproc)" "$SOURCE_DATE_EPOCH" > "$out/settings"
cp "$GITHUB_WORKSPACE/evidence/runner" "$out/runner"
sha256sum "$cc" package/utils/busybox/Makefile .config > "$out/inputs.sha256"
stats() { "$cc" --print-stats > "$out/$1.stats"; }
now() { date +%s%N; }
clean() {
  make "${args[@]}" package/utils/busybox/clean
  # Do not let make silently reuse an existing BusyBox binary or object tree.
  test -z "$(find build_dir/target-* -path '*/busybox-*/*' -type f \( -name '*.o' -o -name busybox \) -print -quit)"
}
compile() {
  local phase=$1 start stop
  clean
  "$cc" --zero-stats
  start=$(now)
  make "${args[@]}" package/utils/busybox/compile
  stop=$(now)
  echo "$(( (stop-start)/1000000 ))" > "$out/$phase.compile-ms"
  stats "$phase"
  find build_dir/target-* -type f -path '*/busybox-*/*' -name '*.o' -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum > "$out/$phase.objects"
  # Select the built target executable, not symlinks or installed copies.
  find build_dir/target-* -type f -path '*/busybox-*/busybox' ! -path '*/ipkg-*/*' ! -path '*/ipkg-install/*' ! -path '*/.pkgdir/*' ! -path '*/_install/*' -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum > "$out/$phase.binaries"
  test -s "$out/$phase.binaries"
  elf=$(awk 'NR==1 {print $2}' "$out/$phase.binaries")
  LC_ALL=C readelf -h "$elf" | grep 'Machine:' | tee "$out/$phase.elf-machine" | grep -q 'X86-64'
  test "$(wc -l < "$out/$phase.objects")" -ge 50
}
compile cold
# Include pack+unpack cost of this package's cache in our conservative sample
# estimate; actual network restore of the full cache is independently timed.
archive="$GITHUB_WORKSPACE/paired-cache.tar.zst"
test ! -e "$archive"
t=$(now); tar -C "$cache" -I 'zstd -T2 -1' -cf "$archive" .; t2=$(now)
mv "$cache" "$cache.cold"; mkdir "$cache"
tar -C "$cache" -xf "$archive"; t3=$(now)
echo "$(( (t2-t)/1000000 ))" > "$out/pack-ms"
echo "$(( (t3-t2)/1000000 ))" > "$out/unpack-ms"
stat -c %s "$archive" > "$out/sample-cache-bytes"
compile warm
hits() { awk '$1 == "direct_cache_hit" || $1 == "preprocessed_cache_hit" {s+=$2} END {print s+0}' "$1"; }
misses() { awk '$1 == "cache_miss" {s+=$2} END {print s+0}' "$1"; }
ch=$(hits "$out/cold.stats"); wh=$(hits "$out/warm.stats")
cm=$(misses "$out/cold.stats"); wm=$(misses "$out/warm.stats")
(( cm >= 50 && wh > ch && wm < cm ))
# Reverse the order for a second pair. The second cold has an independent
# empty cache, at the SAME pathname and with the same prewarmed runner filesystem.
compile warm2
mv "$cache" "$cache.warm"; mkdir "$cache"
compile cold2
(( $(misses "$out/cold2.stats") >= 50 && $(hits "$out/warm2.stats") > $(hits "$out/cold2.stats") && $(misses "$out/warm2.stats") < $(misses "$out/cold2.stats") ))
cmp "$out/warm.binaries" "$out/warm2.binaries"
if cmp "$out/cold.binaries" "$out/cold2.binaries"; then echo identical; else echo independent-cold-digests-differ; fi > "$out/cold-reproducibility"
cmp "$out/cold.objects" "$out/warm.objects"
cmp "$out/cold.binaries" "$out/warm.binaries"
cold=$(cat "$out/cold.compile-ms"); warm=$(cat "$out/warm.compile-ms")
cost=$(( $(cat "$out/pack-ms") + $(cat "$out/unpack-ms") ))
echo "BusyBox only, same runner; clean builds $cold -> $warm ms, pack+unpack $cost ms, hits $ch -> $wh, misses $cm -> $wm" | tee "$out/result" >> "$GITHUB_STEP_SUMMARY"
cold2=$(cat "$out/cold2.compile-ms"); warm2=$(cat "$out/warm2.compile-ms")
echo "Reverse-order check (warm then independent empty cache): $warm2 vs $cold2 ms" | tee -a "$out/result" >> "$GITHUB_STEP_SUMMARY"
(( warm + cost < cold && warm2 + cost < cold2 ))
