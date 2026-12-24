#!/usr/bin/env python3
"""Offline production cache transfer tests. Run with Python 3 and PyYAML."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import yaml


ROOT = Path(__file__).resolve().parents[1]
CC = ROOT / "scripts" / "x86-ccache.sh"


class Fallback(unittest.TestCase):
    def test_restore_outcomes(self):
        prefix = "x86-cc-v2-abi-"
        for name, action, match, tree, expected in [
            ("exact", "success", prefix+"same", "data", True),
            ("compatible", "success", prefix+"previous", "data", True),
            ("miss", "success", "", "", True),
            ("api_error", "failure", "", "", False),
            ("partial_error", "failure", "", "data", False),
            ("partial_silent", "success", "", "data", False),
            ("unexpected_key", "success", "other", "data", False),
            ("empty_hit", "success", prefix+"same", "", False),
            ("symlink", "success", prefix+"same", "link", False),
        ]:
            with self.subTest(name=name), tempfile.TemporaryDirectory() as tmp:
                w = Path(tmp); src = w/"openwrt"; src.mkdir()
                cache = src/".ccache"; marker = src/".x86-enable-ccache"; marker.touch()
                keep = w/"untouched"; keep.mkdir(); (keep/"sentinel").touch()
                if tree == "data":
                    cache.mkdir(); (cache/"entry").touch()
                elif tree == "link":
                    cache.symlink_to(keep, target_is_directory=True)
                env = dict(os.environ, GITHUB_WORKSPACE=tmp, GITHUB_OUTPUT=str(w/"out"),
                           GITHUB_ENV=str(w/"env"), BENCH_LANE="", CACHE_PREFIX=prefix,
                           RESTORE_OUTCOME=action, MATCHED_KEY=match)
                subprocess.run(["bash",CC,"accept-restore"],cwd=src,env=env,check=True,stdout=subprocess.DEVNULL)
                self.assertEqual((w/"out").read_text().strip(),"usable="+str(expected).lower())
                self.assertEqual(marker.exists(),expected)
                self.assertTrue((keep/"sentinel").is_file())
                if not expected:
                    self.assertFalse(cache.exists() or cache.is_symlink())
                    self.assertEqual((w/"env").read_text(),"CCACHE_DISABLE=1\n")

    def test_production_wiring(self):
        steps = yaml.safe_load((ROOT/".github/workflows/build-x86.yml").read_text())["jobs"]["build"]["steps"]
        by = {s["name"]:s for s in steps}
        cc = by["Configure clean build and compiler cache"]["run"]
        self.assertIn('== off ]]; then make defconfig; else', cc)
        restore = by["Restore compatible compiler objects"]
        self.assertEqual(restore["if"], "steps.cc.outputs.enabled == 'true'")
        self.assertTrue(restore["continue-on-error"])
        state = by["Verify optional restore or continue without cache"]
        self.assertEqual(state["if"],restore["if"])
        self.assertEqual(state["env"]["MATCHED_KEY"], "${{ steps.restore.outputs.cache-matched-key }}")
        stats = by["Measure and reset counters before saving"]
        save = by["Save verified compiler objects"]
        self.assertTrue(stats["continue-on-error"] and save["continue-on-error"])
        self.assertEqual(stats["if"], "steps.cache_state.outputs.usable == 'true' && steps.compile.outputs.status == 'success'")
        self.assertEqual(save["if"], "steps.cache_stats.outcome == 'success' && steps.cache_state.outputs.usable == 'true' && steps.restore.outputs.cache-hit != 'true' && github.ref == 'refs/heads/main' && steps.compile.outputs.status == 'success'")
        for name in ["Verify optional restore or continue without cache","Download package","Preflight TUIC source and patches","Compile the firmware"]:
            self.assertFalse(by[name].get("continue-on-error",False))


if __name__ == "__main__":
    unittest.main()
