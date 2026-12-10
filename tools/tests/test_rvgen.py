"""Unit tests for tools/rvgen.py (constrained-random program generator).

Run with:  python3 -m unittest discover -s tools/tests -p test_rvgen.py

Each generated program is assembled with rvasm and run on the golden-model
ISS, and the commit trace is used to check the generator's promises: the
program halts, every memory access is aligned and inside the buffer, the
reserved registers are only written where allowed, and over a handful of
seeds every RV32I instruction appears.
"""

import os
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "tools"))

import rvasm  # noqa: E402
import rvgen  # noqa: E402
import rviss  # noqa: E402

SEEDS = range(1, 13)


def run(seed, blocks=60):
    """Assemble and run one generated program; return (iss, commits)."""
    prog = rvasm.assemble(rvgen.generate(seed, blocks))
    iss = rviss.ISS()
    iss.load_program(prog)
    commits = []
    halted = iss.run(200000, commits.append)
    return iss, commits, halted


def mnemonic(ins):
    """Decode just enough of an instruction to name it (for coverage)."""
    op, f3, f7 = ins & 0x7F, (ins >> 12) & 7, ins >> 25
    if ins == rviss.ECALL:
        return "ecall"
    if ins == rviss.EBREAK:
        return "ebreak"
    simple = {0x37: "lui", 0x17: "auipc", 0x6F: "jal", 0x67: "jalr",
              0x0F: "fence"}
    if op in simple:
        return simple[op]
    if op == 0x63:
        return ["beq", "bne", "?", "?", "blt", "bge", "bltu", "bgeu"][f3]
    if op == 0x03:
        return ["lb", "lh", "lw", "?", "lbu", "lhu", "?", "?"][f3]
    if op == 0x23:
        return ["sb", "sh", "sw"][f3]
    if op == 0x13:
        if f3 == 5:
            return "srai" if f7 == 0x20 else "srli"
        return ["addi", "slli", "slti", "sltiu", "xori", "?", "ori", "andi"][f3]
    if op == 0x33:
        if f3 == 0:
            return "sub" if f7 == 0x20 else "add"
        if f3 == 5:
            return "sra" if f7 == 0x20 else "srl"
        return ["?", "sll", "slt", "sltu", "xor", "?", "or", "and"][f3]
    return "?"


class Generator(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.runs = {s: run(s) for s in SEEDS}

    def test_same_seed_same_program(self):
        self.assertEqual(rvgen.generate(7), rvgen.generate(7))
        self.assertNotEqual(rvgen.generate(7), rvgen.generate(8))

    def test_programs_assemble_and_halt(self):
        for seed, (iss, commits, halted) in self.runs.items():
            with self.subTest(seed=seed):
                self.assertTrue(halted, "seed %d did not halt" % seed)
                self.assertIn(mnemonic(commits[-1].instr), ("ecall", "ebreak"))
                # more than just the header: the random body really ran
                self.assertGreater(len(commits), 100)

    def test_no_illegal_instructions_executed(self):
        for seed, (_, commits, _) in self.runs.items():
            with self.subTest(seed=seed):
                bad = [str(c) for c in commits if mnemonic(c.instr) == "?"]
                self.assertEqual(bad, [])

    def test_memory_accesses_are_aligned_and_in_the_buffer(self):
        for seed, (iss, commits, _) in self.runs.items():
            base = iss.regs[31]
            self.assertEqual(base, rvgen.BUF_BYTES // 2)
            lo, hi = base - rvgen.BUF_BYTES // 2, base + rvgen.BUF_BYTES // 2
            for c in commits:
                op = c.instr & 0x7F
                if op not in (0x03, 0x23):
                    continue
                # every access is off(x31); recompute its address
                imm = (rviss.imm_i(c.instr) if op == 0x03
                       else rviss.imm_s(c.instr))
                self.assertEqual((c.instr >> 15) & 0x1F, 31, str(c))
                width = 1 << ((c.instr >> 12) & 3)
                addr = base + imm
                with self.subTest(seed=seed, commit=str(c)):
                    self.assertEqual(addr % width, 0)
                    self.assertTrue(lo <= addr and addr + width <= hi)

    def test_reserved_registers(self):
        for seed, (_, commits, _) in self.runs.items():
            writes31 = [c for c in commits if c.rd == 31]
            self.assertEqual(len(writes31), 2, "x31 is set once (lui+addi)")
            for c in commits:
                if c.rd == 30:      # loop counter: only addi x30, ...
                    self.assertEqual(mnemonic(c.instr), "addi", str(c))
                if c.rd == 29:      # scratch: only the li header and auipc
                    self.assertIn(mnemonic(c.instr), ("auipc", "lui", "addi"))

    def test_every_rv32i_instruction_is_covered(self):
        seen = set()
        for _, commits, _ in self.runs.values():
            seen |= {mnemonic(c.instr) for c in commits}
        self.assertEqual(sorted(set(rvgen.MNEMONICS) - seen), [])
        # all 40 RV32I instructions, counting fence, ecall and ebreak
        self.assertEqual(len(rvgen.MNEMONICS), 40)

    def test_branches_taken_and_not_taken(self):
        taken = not_taken = 0
        for _, commits, _ in self.runs.values():
            for a, b in zip(commits, commits[1:]):
                if a.instr & 0x7F == 0x63:
                    if b.pc == a.pc + 4:
                        not_taken += 1
                    else:
                        taken += 1
        self.assertGreater(taken, 50)
        self.assertGreater(not_taken, 50)

    def test_x0_destination_is_generated(self):
        text = "".join(rvgen.generate(s) for s in SEEDS)
        self.assertRegex(text, r"\n    \w+ +x0, ")

    def test_jalr_with_odd_offset(self):
        text = "".join(rvgen.generate(s) for s in SEEDS)
        offs = [int(m) for m in re.findall(r"jalr +x\d+, (\d+)\(x29\)", text)]
        self.assertTrue(any(o % 2 for o in offs))
        self.assertTrue(any(o % 2 == 0 for o in offs))

    def test_zero_blocks_is_just_header_and_halt(self):
        iss, commits, halted = run(3, blocks=0)
        self.assertTrue(halted)
        # la (2) + 28 li of 1 or 2 instructions + the halt
        self.assertTrue(31 <= len(commits) <= 59)


if __name__ == "__main__":
    unittest.main()
