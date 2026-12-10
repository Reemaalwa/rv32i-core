#!/usr/bin/env python3
"""rvgen: constrained-random RV32I test-program generator.

Usage:
    python3 tools/rvgen.py --seed N [--blocks N] [-o prog.s]

Writes an assembly program (for tools/rvasm.py) that exercises every RV32I
instruction with random operands, but is built so that it always
terminates and only touches memory it owns. The same seed always gives
the same program, so a failing seed is a complete bug report.

Constraints that keep every program legal and finite:

    x31  base pointer, set once to the middle of a 256-byte .data buffer;
         every load and store is `op rd, off(x31)` with an aligned offset
         in [-128, 128 - width], so all accesses are in range and aligned
    x30  loop counter, only written by loop headers and footers
    x29  auipc scratch for the auipc + jalr pair, written right before use
    x0-x28  free for random results (x0 as rd is allowed and must be
         ignored by the core)

    branches and jumps go forwards only, except the single backward branch
    at the bottom of each counted loop (1-5 iterations, body never writes
    x30), so every program ends at its final ECALL or EBREAK.

Programs are a sequence of random blocks:

    alu     R-type, I-type, shift-immediate, LUI and AUIPC instructions
    li      a full 32-bit constant, biased towards corner values
    mem     a load or store of a random width
    branch  a forward conditional branch over 0-3 random instructions
    jal     a forward JAL over 0-2 instructions (random link register)
    jalr    auipc + JALR over 0-2 instructions, sometimes with an odd
            offset so the target's bit 0 must be cleared
    loop    a counted loop around 2-6 alu/mem/branch instructions
    fence   FENCE (a NOP on this core)

The header loads every free register with a random value and fills the
buffer with random words, so results depend on real data.
"""

import argparse
import random
import sys

FREE_REGS = list(range(0, 29))          # possible destinations (x0..x28)
SRC_REGS = list(range(0, 32))           # anything may be read
BASE, COUNTER, SCRATCH = "x31", "x30", "x29"
BUF_BYTES = 256                         # .data buffer, x31 points to the middle

R_OPS = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
I_OPS = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
SHIFT_I_OPS = ["slli", "srli", "srai"]
LOADS = {"lb": 1, "lh": 2, "lw": 4, "lbu": 1, "lhu": 2}
STORES = {"sb": 1, "sh": 2, "sw": 4}
BRANCHES = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]

# Every RV32I mnemonic a generated program can contain.
MNEMONICS = sorted(set(R_OPS + I_OPS + SHIFT_I_OPS + list(LOADS) + list(STORES)
                       + BRANCHES + ["lui", "auipc", "jal", "jalr", "fence",
                                     "ecall", "ebreak"]))

CORNERS = [0, 1, 2, 0x7FFFFFFF, 0x80000000, 0xFFFFFFFF, 0xFFFFFFFE,
           0x0000FFFF, 0xFFFF0000, 0x00000800, 0x000007FF, 0xFFFFF800]
IMM_CORNERS = [0, 1, -1, 2047, -2048, 0x7FF, -0x800 + 1, 31, 32]


class Generator:
    def __init__(self, seed, blocks=60):
        self.rng = random.Random(seed)
        self.seed = seed
        self.blocks = blocks
        self.lines = []
        self.labels = 0

    # -- operands ------------------------------------------------------------
    def rd(self):
        # mostly real registers, occasionally x0 (the write must vanish)
        return "x%d" % (0 if self.rng.random() < 0.05
                        else self.rng.choice(FREE_REGS[1:]))

    def rs(self):
        return "x%d" % self.rng.choice(SRC_REGS)

    def word(self):
        if self.rng.random() < 0.4:
            return self.rng.choice(CORNERS)
        if self.rng.random() < 0.3:
            return self.rng.randint(-64, 64) & 0xFFFFFFFF
        return self.rng.getrandbits(32)

    def imm12(self):
        if self.rng.random() < 0.3:
            return self.rng.choice(IMM_CORNERS)
        return self.rng.randint(-2048, 2047)

    def label(self):
        self.labels += 1
        return "L%d" % self.labels

    def emit(self, text):
        self.lines.append("    " + text)

    def place(self, label):
        self.lines.append("%s:" % label)

    # -- single instructions -------------------------------------------------
    def alu(self):
        kind = self.rng.random()
        if kind < 0.40:
            self.emit("%-6s %s, %s, %s" % (self.rng.choice(R_OPS), self.rd(),
                                           self.rs(), self.rs()))
        elif kind < 0.70:
            self.emit("%-6s %s, %s, %d" % (self.rng.choice(I_OPS), self.rd(),
                                           self.rs(), self.imm12()))
        elif kind < 0.88:
            self.emit("%-6s %s, %s, %d" % (self.rng.choice(SHIFT_I_OPS),
                                           self.rd(), self.rs(),
                                           self.rng.randint(0, 31)))
        else:
            op = self.rng.choice(["lui", "auipc"])
            self.emit("%-6s %s, 0x%x" % (op, self.rd(), self.rng.getrandbits(20)))

    def mem(self):
        if self.rng.random() < 0.55:
            op, width = self.rng.choice(sorted(LOADS.items()))
            reg = self.rd()
        else:
            op, width = self.rng.choice(sorted(STORES.items()))
            reg = self.rs()
        half = BUF_BYTES // 2
        off = self.rng.randrange(-half, half - width + 1, width)
        self.emit("%-6s %s, %d(%s)" % (op, reg, off, BASE))

    def simple(self):
        """One instruction that cannot change control flow."""
        if self.rng.random() < 0.7:
            self.alu()
        else:
            self.mem()

    # -- blocks --------------------------------------------------------------
    def block_li(self):
        self.emit("li     %s, 0x%08x" % (self.rd(), self.word()))

    def block_branch(self):
        skip = self.label()
        a = self.rs()
        # equal operands half the time for beq/bge/bgeu style coverage
        b = a if self.rng.random() < 0.25 else self.rs()
        self.emit("%-6s %s, %s, %s" % (self.rng.choice(BRANCHES), a, b, skip))
        for _ in range(self.rng.randint(0, 3)):
            self.simple()
        self.place(skip)

    def block_jal(self):
        skip = self.label()
        self.emit("jal    %s, %s" % (self.rd(), skip))
        for _ in range(self.rng.randint(0, 2)):
            self.simple()
        self.place(skip)

    def block_jalr(self):
        n = self.rng.randint(0, 2)
        off = 8 + 4 * n + (1 if self.rng.random() < 0.3 else 0)
        self.emit("auipc  %s, 0" % SCRATCH)
        self.emit("jalr   %s, %d(%s)" % (self.rd(), off, SCRATCH))
        for _ in range(n):
            self.simple()

    def block_loop(self):
        top = self.label()
        self.emit("addi   %s, x0, %d" % (COUNTER, self.rng.randint(1, 5)))
        self.place(top)
        for _ in range(self.rng.randint(2, 6)):
            if self.rng.random() < 0.15:
                self.block_branch()
            else:
                self.simple()
        self.emit("addi   %s, %s, -1" % (COUNTER, COUNTER))
        self.emit("bne    %s, x0, %s" % (COUNTER, top))

    def block_fence(self):
        self.emit("fence")

    # block kind (method name) and relative weight
    BLOCKS = [("alu", 30), ("block_li", 6), ("mem", 20), ("block_branch", 14),
              ("block_jal", 6), ("block_jalr", 6), ("block_loop", 6),
              ("block_fence", 2)]

    # -- whole program -------------------------------------------------------
    def generate(self):
        out = ["# rvgen seed %d: constrained-random RV32I program" % self.seed,
               "# regenerate: python3 tools/rvgen.py --seed %d --blocks %d"
               % (self.seed, self.blocks),
               "    .data",
               "buf:"]
        for _ in range(BUF_BYTES // 4):
            out.append("    .word 0x%08x" % self.word())
        out += ["", "    .text",
                "    la     %s, buf + %d" % (BASE, BUF_BYTES // 2)]
        for r in FREE_REGS[1:]:
            out.append("    li     x%d, 0x%08x" % (r, self.word()))

        names = [n for n, _ in self.BLOCKS]
        weights = [w for _, w in self.BLOCKS]
        for _ in range(self.blocks):
            if self.rng.random() < 0.6:
                self.alu()      # a plain alu block is the most common case
                continue
            getattr(self, self.rng.choices(names, weights)[0])()
        self.emit(self.rng.choice(["ecall", "ebreak"]))
        return "\n".join(out + self.lines) + "\n"


def generate(seed, blocks=60):
    """Return the assembly text of the program for this seed."""
    return Generator(seed, blocks).generate()


def main(argv=None):
    ap = argparse.ArgumentParser(description="constrained-random RV32I programs")
    ap.add_argument("--seed", type=int, required=True)
    ap.add_argument("--blocks", type=int, default=60,
                    help="number of random blocks (default 60)")
    ap.add_argument("-o", "--output", help="write here instead of stdout")
    args = ap.parse_args(argv)
    if args.blocks < 0:
        ap.error("--blocks must be >= 0")
    text = generate(args.seed, args.blocks)
    if args.output:
        with open(args.output, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
    else:
        sys.stdout.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
