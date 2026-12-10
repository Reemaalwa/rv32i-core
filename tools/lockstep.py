#!/usr/bin/env python3
"""lockstep: compare the RTL's commit trace against the golden-model ISS.

Usage:
    python3 tools/lockstep.py PROGRAM [--dmem FILE] --rtl TRACE
                              [--max-steps N] [--context N]

PROGRAM is the .s source or the $readmemh .hex image the RTL ran (with
--dmem for its data image). The ISS runs the same program and its commits
are compared with the RTL trace (tb_core_run +trace=) instruction by
instruction: pc, encoding, register write-back and store must all agree,
and both must end at the same point.

On the first divergence it prints the instruction number, the last few
agreeing instructions for context, both lines, and which fields differ,
then exits with status 1. Exit status 0 means the traces are identical.
"""

import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import rviss  # noqa: E402

_LINE = re.compile(r"(?P<pc>[0-9a-f]{8}) (?P<instr>[0-9a-f]{8})"
                   r"(?: x(?P<rd>\d+) (?P<val>[0-9a-f]{8}))?"
                   r"(?: s(?P<w>[bhw]) (?P<addr>[0-9a-f]{8}) (?P<data>[0-9a-f]{8}))?")


def parse_line(line):
    """Split a trace line into named fields; None if it is malformed."""
    m = _LINE.fullmatch(line.strip())
    if not m:
        return None
    return {
        "pc": m.group("pc"),
        "instr": m.group("instr"),
        "write": ("x%s" % m.group("rd"), m.group("val")) if m.group("rd")
        else None,
        "store": (m.group("w"), m.group("addr"), m.group("data"))
        if m.group("w") else None,
    }


def describe(field, value):
    if value is None:
        return "none"
    if field == "write":
        return "%s <- %s" % value
    if field == "store":
        return "s%s [%s] <- %s" % value
    return value


def differences(rtl, iss):
    """Human-readable list of the fields that differ between two lines."""
    a, b = parse_line(rtl), parse_line(iss)
    if a is None:
        return ["RTL line is malformed"]
    out = []
    for field, name in (("pc", "pc"), ("instr", "instruction"),
                        ("write", "register write"), ("store", "store")):
        if a[field] != b[field]:
            out.append("%s: rtl %s, iss %s" % (name, describe(field, a[field]),
                                                describe(field, b[field])))
    return out


def compare(rtl_lines, iss_lines, context=3):
    """Compare two traces. Returns None if identical, else a report."""
    rtl_lines = [l.rstrip("\r\n") for l in rtl_lines]
    rtl_lines = [l for l in rtl_lines if l.strip()]
    n = min(len(rtl_lines), len(iss_lines))
    for i in range(n):
        if rtl_lines[i].strip() != iss_lines[i]:
            report = ["divergence at instruction %d:" % (i + 1)]
            for k in range(max(0, i - context), i):
                report.append("       %s" % iss_lines[k])
            report.append("  rtl  %s" % rtl_lines[i].strip())
            report.append("  iss  %s" % iss_lines[i])
            report += ["  - %s" % d for d in differences(rtl_lines[i],
                                                         iss_lines[i])]
            return "\n".join(report)
    if len(rtl_lines) != len(iss_lines):
        longer, who = ((rtl_lines, "RTL") if len(rtl_lines) > len(iss_lines)
                       else (iss_lines, "ISS"))
        return ("traces agree for %d instructions, then the %s continues "
                "(RTL %d lines, ISS %d):\n  next  %s"
                % (n, who, len(rtl_lines), len(iss_lines), longer[n].strip()))
    return None


def iss_trace(program, dmem=None, max_steps=100000):
    """Run the ISS and return (trace lines, halted)."""
    iss = rviss.ISS()
    rviss.load_file(iss, program, dmem)
    lines = []
    halted = iss.run(max_steps, lambda c: lines.append(str(c)))
    return lines, halted


def main(argv=None):
    ap = argparse.ArgumentParser(description="RTL vs ISS lockstep check")
    ap.add_argument("program", help=".s source or .hex image the RTL ran")
    ap.add_argument("--dmem", help="initial data memory image")
    ap.add_argument("--rtl", required=True, help="RTL commit trace")
    ap.add_argument("--max-steps", type=int, default=100000)
    ap.add_argument("--context", type=int, default=3,
                    help="agreeing instructions shown before a divergence")
    args = ap.parse_args(argv)

    try:
        lines, halted = iss_trace(args.program, args.dmem, args.max_steps)
        rtl = rviss.read_text(args.rtl).splitlines()
    except rviss.ISSError as e:
        print("lockstep: %s" % e, file=sys.stderr)
        return 2

    report = compare(rtl, lines, args.context)
    if report:
        print("FAIL lockstep %s: %s" % (args.program, report))
        return 1
    print("PASS lockstep %s (%d instructions%s)"
          % (args.program, len(lines), "" if halted else ", no halt"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
