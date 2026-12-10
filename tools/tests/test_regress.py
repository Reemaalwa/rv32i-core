"""Unit tests for tools/regress.py (random lockstep regression driver).

Run with:  python3 -m unittest discover -s tools/tests -p test_regress.py

The RTL simulation is replaced by fake_sim.py (the ISS writing its own
trace, optionally with an injected fault), so these tests check the
driver's bookkeeping; `make regress` runs it against the real RTL.
"""

import io
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import regress  # noqa: E402

FAKE = os.path.join(HERE, "fake_sim.py")


def sim(mode):
    # forward slashes: --sim is split with shlex, which eats backslashes
    return subprocess.list2cmdline([p.replace("\\", "/")
                                    for p in (sys.executable, FAKE, mode)])


class Regress(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.out = self.tmp.name

    def tearDown(self):
        self.tmp.cleanup()

    def run_main(self, *args):
        buf = io.StringIO()
        with redirect_stdout(buf):
            status = regress.main(["--out", self.out, "--blocks", "30"]
                                  + list(args))
        return status, buf.getvalue()

    def test_all_seeds_pass_and_files_are_cleaned_up(self):
        status, out = self.run_main("--seeds", "3", "--start", "10",
                                    "--sim", sim("ok"))
        self.assertEqual(status, 0, out)
        self.assertIn("PASS regress: 3 seeds (10..12)", out)
        self.assertEqual(os.listdir(self.out), [])

    def test_keep_leaves_every_file(self):
        status, _ = self.run_main("--seeds", "2", "--keep", "--sim", sim("ok"))
        self.assertEqual(status, 0)
        self.assertEqual(sorted(os.listdir(self.out)),
                         sorted("seed%d%s" % (n, s) for n in (1, 2)
                                for s in regress.SUFFIXES))

    def test_divergence_is_reported_with_repro_and_files_kept(self):
        status, out = self.run_main("--seeds", "3", "--sim", sim("flip=2"))
        self.assertEqual(status, 1)
        self.assertIn("FAIL seed 2: divergence at instruction", out)
        self.assertIn("register write: rtl x", out)
        self.assertIn("reproduce with:", out)
        self.assertIn("rvgen.py --seed 2 --blocks 30", out)
        self.assertIn("FAIL regress: 1 of 3 seeds failed (seeds 2)", out)
        # only the failing seed's files remain
        self.assertEqual(sorted(os.listdir(self.out)),
                         sorted("seed2" + s for s in regress.SUFFIXES))

    def test_simulation_failure(self):
        status, out = self.run_main("--seeds", "1", "--sim", sim("crash"))
        self.assertEqual(status, 1)
        self.assertIn("simulation failed (exit 1)", out)
        self.assertIn("simulated testbench failure", out)

    def test_missing_trace(self):
        status, out = self.run_main("--seeds", "1", "--sim", sim("notrace"))
        self.assertEqual(status, 1)
        self.assertIn("simulation wrote no trace", out)

    def test_stops_after_max_fail(self):
        status, out = self.run_main("--seeds", "10", "--max-fail", "2",
                                    "--sim", sim("crash"))
        self.assertEqual(status, 1)
        self.assertIn("stopping after 2 failures", out)
        self.assertIn("FAIL regress: 2 of 2 seeds failed (seeds 1, 2)", out)

    def test_missing_simulator(self):
        status, out = self.run_main("--seeds", "1",
                                    "--sim", "no-such-simulator-xyz")
        self.assertEqual(status, 1)
        self.assertIn("cannot run no-such-simulator-xyz", out)


if __name__ == "__main__":
    unittest.main()
