#!/usr/bin/env python3
"""Verify a paired BusyBox sample. Input is evidence only; never execute its contents."""
import re
import sys
from pathlib import Path


def require(ok, message):
    if not ok:
        raise ValueError(message)


def read_map(path):
    rows = path.read_text().splitlines()
    result = {}
    for row in rows:
        m = re.fullmatch(r"([0-9a-f]{64})  ([^\x00-\x1f]+)", row)
        require(m and m[2] not in result, f"Invalid or duplicate record: {path.name}")
        result[m[2]] = m[1]
    return result


def audit(root):
    phases = ("cold", "warm", "warm2", "cold2")
    objs = [read_map(root / (p + ".objects")) for p in phases]
    elfs = [read_map(root / (p + ".binaries")) for p in phases]
    require(len(elfs[0]) == 1 and all(v == elfs[0] for v in elfs), "Final linked ELF differs or is missing")
    binary, digest = next(iter(elfs[0].items()))
    require(re.fullmatch(r"build_dir/target-x86_64[^/]*/busybox-default/busybox-[^/]+/busybox", binary), "Unexpected target ELF")
    tree = binary.rsplit("/", 1)[0] + "/"
    require(all("X86-64" in (root / (p + ".elf-machine")).read_text() for p in phases), "Unexpected ELF architecture")
    require(len(objs[0]) >= 50 and all(v.keys() == objs[0].keys() for v in objs), "Object inventory differs")
    require(all(n.startswith(tree) and n.endswith(".o") and ".." not in Path(n).parts for n in objs[0]), "Unexpected object path")
    # BusyBox applets/Kbuild.src: one input (applets.o). scripts/Makefile.build:
    # the LD -r product built-in.o is regenerated on every build, NOT a cached C translation unit.
    # Allow only this exact relink, only if an independent EMPTY-cache repeat also differs.
    aggregate, link_input = tree + "applets/built-in.o", tree + "applets/applets.o"
    require({aggregate, link_input} <= objs[0].keys(), "Missing applets link input or aggregate")
    cold_drift = {n for n in objs[0] if objs[3][n] != objs[0][n]}
    allowed = {aggregate} & cold_drift
    for i in (1, 2):
        differences = {n for n in objs[0] if objs[i][n] != objs[0][n]}
        require(differences <= allowed, f"Unexpected warm object mismatch: {sorted(differences - allowed)}")
        print(f"{phases[i]}: {len(objs[0])-len(differences)}/{len(objs[0])} object hashes match seed; relink differences: {sorted(differences)}")
    print(f"Independent empty-cache build changed {len(cold_drift)} intermediate hashes; all four linked ELF hashes: {digest}")
    cost = sum(int((root / k).read_text()) for k in ("pack-ms", "unpack-ms"))
    require(cost >= 0, "Invalid cache transfer overhead")
    parsed = {}
    for phase in phases:
        stats = dict(line.split("\t") for line in (root / (phase + ".stats")).read_text().splitlines())
        hits = int(stats["direct_cache_hit"]) + int(stats["preprocessed_cache_hit"])
        misses = int(stats["cache_miss"])
        ms = int((root / (phase + ".compile-ms")).read_text())
        require(ms > 0 and hits >= 0 and misses >= 0, "Invalid timing or stats")
        parsed[phase] = hits, misses, ms
    for c, w in (("cold", "warm"), ("cold2", "warm2")):
        ch, cm, ct = parsed[c]
        wh, wm, wt = parsed[w]
        require(cm >= 50 and wh > ch and wm < cm, "No cache reuse benefit")
        saving = ct - wt - cost
        require(saving > 0, "No positive net gain")
        print(f"{c}/{w}: {ct} ms -> {wt} ms + {cost} ms local archive cost; net saving {saving} ms ({saving/ct:.2%}); hits {ch}/{wh}, misses {cm}/{wm}")


if __name__ == "__main__":
    audit(Path(sys.argv[1]))
