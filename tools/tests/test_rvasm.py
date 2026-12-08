"""Unit tests for tools/rvasm.py.

Run with:  python3 -m unittest discover -s tools/tests -v   (or make test_asm)

Expected encodings are written out by hand from the RISC-V unprivileged
ISA spec (chapter 2 base formats and the RV32I opcode map), not computed
with the assembler's own field encoders. Immediates are also checked by
an independent decoder that reassembles them from the spec's bit layout.
"""

import os
import random
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "tools"))

import rvasm  # noqa: E402
from rvasm import AsmError, assemble  # noqa: E402


def words(src):
    return assemble(src).words


def one(src):
    w = words(src)
    assert len(w) == 1, w
    return w[0]


# rd = a0 (x10), rs1 = a1 (x11), rs2 = a2 (x12) everywhere below.
SPEC_VECTORS = {
    # R-type: funct7 | rs2 | rs1 | funct3 | rd | 0110011
    "add  a0, a1, a2": 0x00C58533,
    "sub  a0, a1, a2": 0x40C58533,
    "sll  a0, a1, a2": 0x00C59533,
    "slt  a0, a1, a2": 0x00C5A533,
    "sltu a0, a1, a2": 0x00C5B533,
    "xor  a0, a1, a2": 0x00C5C533,
    "srl  a0, a1, a2": 0x00C5D533,
    "sra  a0, a1, a2": 0x40C5D533,
    "or   a0, a1, a2": 0x00C5E533,
    "and  a0, a1, a2": 0x00C5F533,
    # I-type ALU, imm = -5 (0xFFB)
    "addi  a0, a1, -5": 0xFFB58513,
    "slti  a0, a1, -5": 0xFFB5A513,
    "sltiu a0, a1, -5": 0xFFB5B513,
    "xori  a0, a1, -5": 0xFFB5C513,
    "ori   a0, a1, -5": 0xFFB5E513,
    "andi  a0, a1, -5": 0xFFB5F513,
    # shifts, shamt = 7
    "slli a0, a1, 7": 0x00759513,
    "srli a0, a1, 7": 0x0075D513,
    "srai a0, a1, 7": 0x4075D513,
    # loads, offset 16
    "lb  a0, 16(a1)": 0x01058503,
    "lh  a0, 16(a1)": 0x01059503,
    "lw  a0, 16(a1)": 0x0105A503,
    "lbu a0, 16(a1)": 0x0105C503,
    "lhu a0, 16(a1)": 0x0105D503,
    # stores, offset 16
    "sb a2, 16(a1)": 0x00C58823,
    "sh a2, 16(a1)": 0x00C59823,
    "sw a2, 16(a1)": 0x00C5A823,
    # branches, target = this instruction + 16
    "beq  a1, a2, . + 16": 0x00C58863,
    "bne  a1, a2, . + 16": 0x00C59863,
    "blt  a1, a2, . + 16": 0x00C5C863,
    "bge  a1, a2, . + 16": 0x00C5D863,
    "bltu a1, a2, . + 16": 0x00C5E863,
    "bgeu a1, a2, . + 16": 0x00C5F863,
    # U/J/jalr/system
    "lui   a0, 0x12345": 0x12345537,
    "auipc a0, 0x12345": 0x12345517,
    "jal   ra, . + 8": 0x008000EF,
    "jalr  a0, 4(a1)": 0x00458567,
    "fence": 0x0FF0000F,
    "ecall": 0x00000073,
    "ebreak": 0x00100073,
}

EDGE_VECTORS = {
    "sb   x5, -1(x6)": 0xFE530FA3,
    "lbu  x7, 2047(x8)": 0x7FF44383,
    "addi x1, x0, -2048": 0x80000093,
    "slli x1, x2, 31": 0x01F11093,
    "srai x1, x2, 3": 0x40315093,
    "sub  x1, x2, x3": 0x403100B3,
    "sra  x5, x6, x7": 0x407352B3,
    "beq  x1, x2, . - 4096": 0x80208063,
    "jal  x0, . - 4": 0xFFDFF06F,
    "jal  x0, . + 0xffffe": 0x7FFFF06F,
    "jal  x0, . - 0x100000": 0x8000006F,
    "lui  a0, 0xfffff": 0xFFFFF537,
    "fence r, w": 0x0210000F,
    "fence iorw, iorw": 0x0FF0000F,
}


# Independent immediate decoders, straight from the spec's figures.
def bit(w, i):
    return (w >> i) & 1


def sext(v, bits):
    return v - (1 << bits) if v & (1 << (bits - 1)) else v


def dec_b(w):
    v = (bit(w, 31) << 12) | (bit(w, 7) << 11) | (((w >> 25) & 0x3F) << 5) \
        | (((w >> 8) & 0xF) << 1)
    return sext(v, 13)


def dec_j(w):
    v = (bit(w, 31) << 20) | (((w >> 12) & 0xFF) << 12) | (bit(w, 20) << 11) \
        | (((w >> 21) & 0x3FF) << 1)
    return sext(v, 21)


def dec_s(w):
    return sext((((w >> 25) & 0x7F) << 5) | ((w >> 7) & 0x1F), 12)


def dec_i(w):
    return sext(w >> 20, 12)


def run_li_sequence(ws):
    """Execute a lui/addi sequence (the only things li emits); return regs."""
    regs = [0] * 32
    for w in ws:
        op, rd, rs1 = w & 0x7F, (w >> 7) & 31, (w >> 15) & 31
        if op == 0x37:
            val = w & 0xFFFFF000
        elif op == 0x13 and (w >> 12) & 7 == 0:
            val = (regs[rs1] + dec_i(w)) & 0xFFFFFFFF
        else:
            raise AssertionError("li emitted %08x" % w)
        if rd:
            regs[rd] = val
    return regs


def read_hex_image(path):
    """Parse a $readmemh file into {word address: value}."""
    out, addr = {}, 0
    with open(path) as f:
        for line in f:
            line = line.split("//")[0].strip()
            for tok in line.split():
                if tok.startswith("@"):
                    addr = int(tok[1:], 16)
                else:
                    out[addr] = int(tok, 16)
                    addr += 1
    return out


class SpecEncodings(unittest.TestCase):
    def test_every_rv32i_instruction(self):
        mnems = {src.split()[0] for src in SPEC_VECTORS}
        self.assertEqual(len(mnems), 40, "one vector per RV32I instruction")
        for src, expect in SPEC_VECTORS.items():
            with self.subTest(src=src):
                self.assertEqual(one(src), expect, "%08x" % one(src))

    def test_edge_cases(self):
        for src, expect in EDGE_VECTORS.items():
            with self.subTest(src=src):
                self.assertEqual(one(src), expect, "%08x" % one(src))

    def test_abi_and_numeric_register_names_agree(self):
        for i, name in enumerate(rvasm.ABI_NAMES):
            with self.subTest(name=name):
                self.assertEqual(one("add %s, %s, %s" % (name, name, name)),
                                 one("add x%d, x%d, x%d" % (i, i, i)))
        self.assertEqual(one("mv fp, s0"), one("mv x8, x8"))
        self.assertEqual(one("ADD A0, A1, A2"), SPEC_VECTORS["add  a0, a1, a2"])


class ImmediateRoundTrip(unittest.TestCase):
    def setUp(self):
        self.rng = random.Random(2026)

    def test_branch_offsets(self):
        offs = [-4096, -4094, -2, 0, 2, 2046, 2048, 4094]
        offs += [self.rng.randrange(-2048, 2047) * 2 for _ in range(300)]
        for off in offs:
            w = one("bge x3, x4, . + (%d)" % off)
            self.assertEqual(dec_b(w), off)
            self.assertEqual(w & 0x01FFF07F, (4 << 20) | (3 << 15) | (5 << 12) | 0x63)

    def test_jump_offsets(self):
        offs = [-(1 << 20), -2, 0, 2, 2048, (1 << 20) - 2]
        offs += [self.rng.randrange(-(1 << 19), 1 << 19) * 2 for _ in range(300)]
        for off in offs:
            w = one("jal x9, . + (%d)" % off)
            self.assertEqual(dec_j(w), off)
            self.assertEqual(w & 0xFFF, (9 << 7) | 0x6F)

    def test_store_and_load_offsets(self):
        for off in [-2048, -1, 0, 1, 31, 32, 2047] + \
                [self.rng.randrange(-2048, 2048) for _ in range(200)]:
            self.assertEqual(dec_s(one("sh x1, %d(x2)" % off)), off)
            self.assertEqual(dec_i(one("lhu x1, %d(x2)" % off)), off)

    def test_branches_relative_to_their_own_address(self):
        ws = words("nop\nnop\nback: nop\nnop\nbne x1, x2, back\nblt x1, x2, fwd\n"
                   "nop\nfwd: nop\njal back")
        self.assertEqual(dec_b(ws[4]), -8)
        self.assertEqual(dec_b(ws[5]), 8)
        self.assertEqual(dec_j(ws[8]), 8 - 32)


class Pseudo(unittest.TestCase):
    CASES = {
        "nop": ["addi x0, x0, 0"],
        "mv a0, a1": ["addi a0, a1, 0"],
        "not a0, a1": ["xori a0, a1, -1"],
        "neg a0, a1": ["sub a0, x0, a1"],
        "seqz a0, a1": ["sltiu a0, a1, 1"],
        "snez a0, a1": ["sltu a0, x0, a1"],
        "sltz a0, a1": ["slt a0, a1, x0"],
        "sgtz a0, a1": ["slt a0, x0, a1"],
        "j . + 12": ["jal x0, . + 12"],
        "jal . + 12": ["jal ra, . + 12"],
        "jr a1": ["jalr x0, 0(a1)"],
        "jalr a1": ["jalr ra, 0(a1)"],
        "jalr a0, a1, -3": ["jalr a0, -3(a1)"],
        "lw a0, (a1)": ["lw a0, 0(a1)"],
        "ret": ["jalr x0, 0(ra)"],
        "beqz a1, . + 8": ["beq a1, x0, . + 8"],
        "bnez a1, . + 8": ["bne a1, x0, . + 8"],
        "blez a1, . + 8": ["bge x0, a1, . + 8"],
        "bgez a1, . + 8": ["bge a1, x0, . + 8"],
        "bltz a1, . + 8": ["blt a1, x0, . + 8"],
        "bgtz a1, . + 8": ["blt x0, a1, . + 8"],
        "bgt a1, a2, . + 8": ["blt a2, a1, . + 8"],
        "ble a1, a2, . + 8": ["bge a2, a1, . + 8"],
        "bgtu a1, a2, . + 8": ["bltu a2, a1, . + 8"],
        "bleu a1, a2, . + 8": ["bgeu a2, a1, . + 8"],
    }

    def test_expansions(self):
        for src, expansion in self.CASES.items():
            with self.subTest(src=src):
                self.assertEqual(words(src), words("\n".join(expansion)))

    def test_ret_known_encoding(self):
        self.assertEqual(one("ret"), 0x00008067)
        self.assertEqual(one("nop"), 0x00000013)

    def test_li_exact_sequences(self):
        cases = {
            "li a0, -1": [0xFFF00513],
            "li a0, 2047": [0x7FF00513],
            "li a0, 0x1000": [0x00001537],             # lui only
            "li a0, 0x12345678": [0x12345537, 0x67850513],
            "li a0, 0x12345878": [0x12346537, 0x87850513],  # lo bit 11 set
            "li a0, 0x800": [0x00001537, 0x80050513],
            "li a0, 0xffffffff": [0xFFF00513],          # same as -1
            "li a0, 0x80000000": [0x80000537],
        }
        for src, expect in cases.items():
            with self.subTest(src=src):
                self.assertEqual(words(src), expect)

    def test_li_loads_any_32_bit_value(self):
        rng = random.Random(7)
        vals = [0, 1, -1, 2047, 2048, -2048, -2049, 0x7FFFFFFF, -(1 << 31),
                0xFFFFF800, 0x7FFFF800, 0xFFFFFFFF, 0x00000FFF, 0xABCDE000]
        vals += [rng.randrange(-(1 << 31), 1 << 32) for _ in range(2000)]
        for v in vals:
            ws = words("li t3, %d" % v)
            self.assertEqual(run_li_sequence(ws)[28], v & 0xFFFFFFFF, hex(v))

    def test_li_with_forward_symbol_reserves_two_words(self):
        prog = assemble("li a0, later\nlater: nop\n.equ BIG, 5\n")
        self.assertEqual(prog.symbols["later"], 8)
        self.assertEqual(run_li_sequence(prog.words[:2])[10], 8)

    def test_la_call_tail(self):
        prog = assemble(".data\n.org 0x1234\nbuf: .word 1\n.text\n"
                        "la a0, buf\ncall f\ntail f\nf: ret")
        ws = prog.words
        self.assertEqual(run_li_sequence(ws[:2])[10], 0x1234)
        # call f at 8: auipc ra, %hi(16) ; jalr ra, %lo(16)(ra)
        self.assertEqual(ws[2], 0x00000097)
        self.assertEqual(ws[3], 0x010080E7)
        # tail f at 16: auipc t1 ; jalr x0, 8(t1)   (f is at 24)
        self.assertEqual(ws[4], 0x00000317)
        self.assertEqual(ws[5], 0x00830067)


class DataAndDirectives(unittest.TestCase):
    def test_data_little_endian(self):
        p = assemble(".data\n.byte 1, 2, 0xff\n.byte -1\n.half 0x1234, -2\n"
                     ".word 0xdeadbeef\n")
        self.assertEqual(p.data_words(), {0: 0xFF_FF_02_01, 1: 0xFFFE1234,
                                          2: 0xDEADBEEF})

    def test_strings_align_space(self):
        p = assemble('.data\ns: .asciz "hi\\n"\n.align 2\nw: .word 7\n'
                     'z: .space 3\nend:\n')
        self.assertEqual(p.symbols, {"s": 0, "w": 4, "z": 8, "end": 11})
        self.assertEqual(p.data_words()[0], 0x000A6968)
        self.assertEqual(p.data_words()[1], 7)

    def test_text_align_pads_with_nops(self):
        p = assemble("ecall\n.align 4\nx: ebreak")
        self.assertEqual(p.symbols["x"], 16)
        self.assertEqual(p.words, [0x73, 0x13, 0x13, 0x13, 0x00100073])

    def test_sections_have_separate_address_spaces(self):
        p = assemble(".data\nd: .word 5\n.text\nt: nop\n.data\ne: .word 6")
        self.assertEqual((p.symbols["d"], p.symbols["t"], p.symbols["e"]),
                         (0, 0, 4))

    def test_expressions(self):
        cases = {"1 + 2 * 3": 7, "(1 + 2) * 3": 9, "1 << 4 | 1": 17,
                 "~0 & 0xff": 255, "-7 / 2": -3, "-7 % 2": -1, "0b1010": 10,
                 "0o17": 15, "'A'": 65, "'\\n'": 10, "1_000": 1000,
                 "010": 10, "%hi(0x12345fff)": 0x12346, "%lo(0x12345fff)": -1}
        for expr, val in cases.items():
            with self.subTest(expr=expr):
                self.assertEqual(rvasm.eval_expr(expr, {}), val)

    def test_hi_lo_reconstruct(self):
        rng = random.Random(3)
        for v in [0, 0x7FF, 0x800, 0xFFFFFFFF] + \
                [rng.randrange(1 << 32) for _ in range(500)]:
            self.assertEqual(((rvasm.hi20(v) << 12) + rvasm.lo12(v))
                             & 0xFFFFFFFF, v)

    def test_comments_and_multiple_labels(self):
        p = assemble("a: b:  addi x1, x0, ';' # c\n// whole line\nc: ; empty\n")
        self.assertEqual(p.words, [0x03B00093])
        self.assertEqual(p.symbols, {"a": 0, "b": 0, "c": 4})

    def test_hi_lo_relocations_in_instructions(self):
        p = assemble(".equ ADDR, 0x12345fff\nlui a0, %hi(ADDR)\n"
                     "lw a1, %lo(ADDR)(a0)\n")
        self.assertEqual(p.words, [0x12346537, 0xFFF52583])


class Golden(unittest.TestCase):
    """The assembly sources reproduce the hand-encoded images bit for bit."""

    def check(self, name):
        with open(os.path.join(ROOT, "programs", name + ".s")) as f:
            prog = assemble(f.read())
        gold = read_hex_image(os.path.join(HERE, "golden", name + ".hex"))
        self.assertEqual(prog.words, [gold[i] for i in range(len(gold))])
        gpath = os.path.join(HERE, "golden", name + ".dmem")
        if os.path.exists(gpath):
            nonzero = {a: v for a, v in prog.data_words().items() if v}
            self.assertEqual(nonzero, read_hex_image(gpath))

    def test_sum(self):
        self.check("sum")

    def test_array_sum(self):
        self.check("array_sum")

    def test_output_images_round_trip(self):
        prog = assemble(".data\n.org 0x10\n.word 1, 2\n.org 0x40\n.word 3\n"
                        ".text\nnop\nebreak")
        text = read_hex_image_text(prog.text_hex("t"))
        self.assertEqual(text, {0: 0x13, 1: 0x00100073})
        self.assertEqual(read_hex_image_text(prog.data_hex()),
                         {4: 1, 5: 2, 16: 3})
        self.assertEqual(read_hex_image_text(assemble("nop").data_hex()), {0: 0})


def read_hex_image_text(text):
    import tempfile
    with tempfile.NamedTemporaryFile("w", suffix=".hex", delete=False) as f:
        f.write(text)
    try:
        return read_hex_image(f.name)
    finally:
        os.unlink(f.name)


class Errors(unittest.TestCase):
    CASES = {
        "addi x1, x0, 2048": "12 signed bits",
        "lw x1, -2049(x2)": "12 signed bits",
        "sw x1, 2048(x2)": "12 signed bits",
        "slli x1, x1, 32": "shift amount",
        "beq x1, x2, . + 3": "odd",
        "beq x1, x2, . + 4096": "out of range",
        "jal x1, . + 0x100000": "out of range",
        "lui x1, 0x100000": "20 bits",
        "li x1, 0x100000000": "32 bits",
        "add x1, x2, x32": "register",
        "add x1, x2": "takes 3 operands",
        "frob x1": "unknown instruction",
        ".frob 1": "unknown directive",
        "j nowhere": "undefined symbol",
        "a: nop\na: nop": "defined twice",
        "x1: nop": "reserved",
        ".data\nadd x1, x2, x3": "outside .text",
        ".byte 1\nnop": "unaligned",
        ".data\n.byte 256": "does not fit",
        ".org 8\n.org 4": "backwards",
        "fence rx, w": "fence set",
        "addi x1, x0, (1 +": "bad expression",
        "lw x1, 4": "offset(register)",
        ".equ N, LATER\nLATER: nop": "defined earlier",
    }

    def test_errors_are_reported_with_line_numbers(self):
        for src, needle in self.CASES.items():
            with self.subTest(src=src):
                with self.assertRaises(AsmError) as cm:
                    assemble(src)
                self.assertIn(needle, str(cm.exception))
                self.assertRegex(str(cm.exception), r"^line \d+: ")

    def test_error_line_number_is_correct(self):
        with self.assertRaises(AsmError) as cm:
            assemble("nop\n\n# c\n  addi x1, x0, 99999\nnop")
        self.assertEqual(cm.exception.lineno, 4)


class CommandLine(unittest.TestCase):
    def test_writes_both_images(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "p.s")
            with open(src, "w") as f:
                f.write(".data\nv: .word 0x55\n.text\nlw a0, v(x0)\necall\n")
            self.assertEqual(rvasm.main([src, "-o", os.path.join(d, "o", "p.hex")]), 0)
            self.assertEqual(read_hex_image(os.path.join(d, "o", "p.hex")),
                             {0: 0x00002503, 1: 0x73})
            self.assertEqual(read_hex_image(os.path.join(d, "o", "p.dmem")),
                             {0: 0x55})

    def test_error_exit_status(self):
        import io
        import tempfile
        from contextlib import redirect_stderr
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "bad.s")
            with open(src, "w") as f:
                f.write("nop\nbogus x1\n")
            err = io.StringIO()
            with redirect_stderr(err):
                self.assertEqual(rvasm.main([src]), 1)
            self.assertTrue(re.search(r"bad\.s: line 2: unknown instruction",
                                      err.getvalue()), err.getvalue())
            self.assertFalse(os.path.exists(os.path.join(d, "bad.hex")))


if __name__ == "__main__":
    unittest.main()
