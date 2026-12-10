"""Stand-in for the RTL simulation, used by test_regress.py.

Takes tb_core_run's plusargs (+imem= +dmem= +trace= ...), runs the program
on the ISS and writes its trace, so regress.py can be tested without
Icarus. A mode argument before the plusargs injects faults:

    ok          correct trace
    flip=<seed> flip one bit of a register write-back in that seed's trace
    crash       print a FAIL line and exit 1, like a $fatal in the testbench
    notrace     exit cleanly without writing a trace
"""

import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import lockstep  # noqa: E402


def main(argv):
    mode = argv[0]
    plus = dict(a[1:].split("=", 1) for a in argv[1:] if "=" in a)
    if mode == "crash":
        print("FAIL tb_core_run: simulated testbench failure")
        return 1
    if mode == "notrace":
        return 0
    lines, _ = lockstep.iss_trace(plus["imem"], plus.get("dmem"))
    m = re.match(r"flip=(\d+)$", mode)
    if m and os.path.basename(plus["imem"]) == "seed%s.hex" % m.group(1):
        # corrupt the 40th instruction that writes a register
        writes = [i for i, l in enumerate(lines) if " x" in l]
        i = writes[40]
        last = lines[i][-1]
        lines[i] = lines[i][:-1] + ("1" if last == "0" else "0")
    with open(plus["trace"], "w", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
