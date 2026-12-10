#!/usr/bin/env python3
"""regress: random lockstep regression, RTL vs golden-model ISS.

Usage:
    python3 tools/regress.py [--seeds N] [--start S] [--blocks N]
                             [--sim "vvp -n build/tb_core_run.vvp"]
                             [--out build/rand] [--keep] [--max-fail N]

For each seed S, S+1, ... S+N-1:

    1. tools/rvgen.py writes a constrained-random program (seed<n>.s),
    2. tools/rvasm.py assembles it (seed<n>.hex, seed<n>.dmem),
    3. the RTL simulation runs it and writes its commit trace
       (<sim> +quiet +imem=... +dmem=... +trace=seed<n>.trace),
    4. tools/lockstep.py compares that trace with the ISS, instruction by
       instruction.

A seed passes when the simulation exits cleanly and the traces are
identical. Files of passing seeds are deleted unless --keep is given;
files of failing seeds are always kept, and the summary prints the
commands that reproduce each failure. Stops after --max-fail failures
(default 5). Exit status: 0 all passed, 1 some seed failed, 2 bad usage.
"""

import argparse
import os
import shlex
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import lockstep  # noqa: E402
import rvasm  # noqa: E402
import rvgen  # noqa: E402

DEFAULT_SIM = "vvp -n build/tb_core_run.vvp"
SUFFIXES = (".s", ".hex", ".dmem", ".trace")


class SeedResult:
    def __init__(self, seed, ok, detail="", instructions=0):
        self.seed, self.ok = seed, ok
        self.detail, self.instructions = detail, instructions


def write(path, text):
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)


def run_seed(seed, sim, out, blocks=60, max_steps=200000):
    """Generate, assemble, simulate and lockstep-check one seed."""
    stem = os.path.join(out, "seed%d" % seed)
    src, hexf, dmem, trace = (stem + s for s in SUFFIXES)
    text = rvgen.generate(seed, blocks)
    write(src, text)
    try:
        prog = rvasm.assemble(text)
    except rvasm.AsmError as e:
        return SeedResult(seed, False, "assembler: %s" % e)
    write(hexf, prog.text_hex("rvgen seed %d" % seed))
    write(dmem, prog.data_hex("rvgen seed %d" % seed))
    if os.path.exists(trace):
        os.remove(trace)

    cmd = sim + ["+quiet", "+imem=" + hexf, "+dmem=" + dmem,
                 "+trace=" + trace, "+max_cycles=%d" % max_steps]
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True)
    except OSError as e:
        return SeedResult(seed, False, "cannot run %s: %s" % (cmd[0], e))
    output = proc.stdout + proc.stderr
    # $fatal in Icarus still exits 0 in some versions, so look at the text
    if proc.returncode != 0 or "FAIL" in output or "FATAL" in output.upper():
        tail = "\n".join(output.strip().splitlines()[-5:])
        return SeedResult(seed, False, "simulation failed (exit %d):\n%s"
                          % (proc.returncode, tail))
    if not os.path.exists(trace):
        return SeedResult(seed, False, "simulation wrote no trace")

    iss_lines, halted = lockstep.iss_trace(hexf, dmem, max_steps)
    if not halted:
        return SeedResult(seed, False, "ISS did not halt in %d steps" % max_steps)
    with open(trace, encoding="utf-8") as f:
        report = lockstep.compare(f.read().splitlines(), iss_lines)
    if report:
        return SeedResult(seed, False, report)
    return SeedResult(seed, True, instructions=len(iss_lines))


def repro(seed, sim, out, blocks):
    stem = os.path.join(out, "seed%d" % seed).replace(os.sep, "/")
    return ("  python3 tools/rvgen.py --seed %d --blocks %d -o %s.s\n"
            "  python3 tools/rvasm.py %s.s -o %s.hex --dmem %s.dmem\n"
            "  %s +imem=%s.hex +dmem=%s.dmem +trace=%s.trace\n"
            "  python3 tools/lockstep.py %s.hex --dmem %s.dmem --rtl %s.trace"
            % (seed, blocks, stem, stem, stem, stem, " ".join(sim), stem, stem,
               stem, stem, stem, stem))


def main(argv=None):
    ap = argparse.ArgumentParser(description="random RTL-vs-ISS regression")
    ap.add_argument("--seeds", type=int, default=50, help="how many seeds")
    ap.add_argument("--start", type=int, default=1, help="first seed")
    ap.add_argument("--blocks", type=int, default=60,
                    help="random blocks per program (rvgen --blocks)")
    ap.add_argument("--sim", default=DEFAULT_SIM,
                    help="simulator command; plusargs are appended")
    ap.add_argument("--out", default=os.path.join("build", "rand"))
    ap.add_argument("--keep", action="store_true",
                    help="keep the files of passing seeds too")
    ap.add_argument("--max-fail", type=int, default=5)
    args = ap.parse_args(argv)
    if args.seeds < 1 or args.blocks < 0 or args.max_fail < 1:
        ap.error("--seeds and --max-fail must be >= 1, --blocks >= 0")

    sim = shlex.split(args.sim)
    os.makedirs(args.out, exist_ok=True)
    t0 = time.time()
    passed, failed, total = 0, [], 0
    for seed in range(args.start, args.start + args.seeds):
        r = run_seed(seed, sim, args.out, args.blocks)
        if r.ok:
            passed += 1
            total += r.instructions
            if not args.keep:
                for s in SUFFIXES:
                    p = os.path.join(args.out, "seed%d%s" % (seed, s))
                    if os.path.exists(p):
                        os.remove(p)
        else:
            failed.append(r)
            print("FAIL seed %d: %s" % (seed, r.detail))
            print("reproduce with:\n%s" % repro(seed, sim, args.out, args.blocks))
            if len(failed) >= args.max_fail:
                print("stopping after %d failures" % len(failed))
                break

    secs = time.time() - t0
    if failed:
        print("FAIL regress: %d of %d seeds failed (seeds %s)"
              % (len(failed), passed + len(failed),
                 ", ".join(str(r.seed) for r in failed)))
        return 1
    print("PASS regress: %d seeds (%d..%d), %d instructions in lockstep, "
          "%.1fs" % (passed, args.start, args.start + args.seeds - 1, total,
                     secs))
    return 0


if __name__ == "__main__":
    sys.exit(main())
