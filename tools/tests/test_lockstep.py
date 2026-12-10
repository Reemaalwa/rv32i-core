"""Unit tests for tools/lockstep.py (RTL vs ISS trace comparison).

Run with:  python3 -m unittest discover -s tools/tests -p test_lockstep.py
"""

import io
import os
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "tools"))

import lockstep  # noqa: E402
from lockstep import compare, parse_line  # noqa: E402

GOLDEN = os.path.join(ROOT, "tb", "data", "sum.trace")
TRACE = [
    "00000000 00a00093 x1 0000000a",
    "00000004 00102023 sw 00000000 0000000a",
    "00000008 00000463",
    "00000010 00100073",
]


def mutate(i, old, new):
    t = list(TRACE)
    t[i] = t[i].replace(old, new)
    return t


class Compare(unittest.TestCase):
    def test_identical_traces_pass(self):
        self.assertIsNone(compare(TRACE, TRACE))

    def test_crlf_and_trailing_blank_lines_are_ignored(self):
        rtl = [l + "\r\n" for l in TRACE] + ["\r\n"]
        self.assertIsNone(compare(rtl, TRACE))

    def test_register_value_mismatch(self):
        r = compare(mutate(0, "0000000a", "0000000b"), TRACE)
        self.assertIn("divergence at instruction 1:", r)
        self.assertIn("register write: rtl x1 <- 0000000b, iss x1 <- 0000000a", r)

    def test_wrong_destination_and_missing_write(self):
        r = compare(mutate(0, " x1 ", " x2 "), TRACE)
        self.assertIn("rtl x2 <- 0000000a, iss x1 <- 0000000a", r)
        r = compare(mutate(0, " x1 0000000a", ""), TRACE)
        self.assertIn("register write: rtl none, iss x1 <- 0000000a", r)

    def test_store_mismatch(self):
        r = compare(mutate(1, "sw 00000000", "sh 00000000"), TRACE)
        self.assertIn("divergence at instruction 2:", r)
        self.assertIn("store: rtl sh [00000000] <- 0000000a, "
                      "iss sw [00000000] <- 0000000a", r)

    def test_control_flow_divergence_names_the_pc(self):
        t = list(TRACE)
        t[3] = "0000000c 00000013"
        r = compare(t, TRACE)
        self.assertIn("divergence at instruction 4:", r)
        self.assertIn("pc: rtl 0000000c, iss 00000010", r)
        self.assertIn("instruction: rtl 00000013, iss 00100073", r)
        # the three agreeing instructions before it are shown
        for line in TRACE[:3]:
            self.assertIn(line, r)

    def test_length_mismatch(self):
        r = compare(TRACE[:3], TRACE)
        self.assertIn("agree for 3 instructions, then the ISS continues", r)
        self.assertIn("00000010 00100073", r)
        r = compare(TRACE + ["00000014 00000013"], TRACE)
        self.assertIn("then the RTL continues", r)

    def test_malformed_rtl_line(self):
        r = compare(mutate(2, "00000463", "0463"), TRACE)
        self.assertIn("RTL line is malformed", r)

    def test_parse_line(self):
        self.assertEqual(parse_line("00000004 00102023 sw 00000000 0000000a"),
                         {"pc": "00000004", "instr": "00102023", "write": None,
                          "store": ("w", "00000000", "0000000a")})
        self.assertIsNone(parse_line("4 13"))


class EndToEnd(unittest.TestCase):
    def run_main(self, *args):
        out = io.StringIO()
        with redirect_stdout(out):
            status = lockstep.main(list(args))
        return status, out.getvalue()

    def test_golden_rtl_trace_matches_the_iss(self):
        status, out = self.run_main(os.path.join(ROOT, "programs", "sum.s"),
                                    "--rtl", GOLDEN)
        self.assertEqual(status, 0, out)
        self.assertIn("PASS lockstep", out)
        self.assertIn("(38 instructions)", out)

    def test_corrupted_trace_fails(self):
        with open(GOLDEN) as f:
            lines = f.read().splitlines()
        lines[20] = lines[20][:-1] + ("0" if lines[20][-1] != "0" else "1")
        with tempfile.TemporaryDirectory() as d:
            bad = os.path.join(d, "bad.trace")
            with open(bad, "w") as f:
                f.write("\n".join(lines) + "\n")
            status, out = self.run_main(
                os.path.join(ROOT, "programs", "sum.s"), "--rtl", bad)
        self.assertEqual(status, 1)
        self.assertIn("divergence at instruction 21:", out)


if __name__ == "__main__":
    unittest.main()
