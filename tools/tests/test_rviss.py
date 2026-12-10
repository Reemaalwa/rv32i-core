"""Unit tests for tools/rviss.py, the golden-model ISS.

Run with:  python3 -m unittest discover -s tools/tests -v   (or make test_iss)

Expected values are worked out by hand from the RISC-V unprivileged spec
(two's-complement wrap-around, shift amounts from the low 5 bits, signed
vs unsigned compares, little-endian memory, JALR clearing bit 0, ...).
Snippets are assembled with rvasm, whose encodings are tested separately
against the spec in test_rvasm.py.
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

import rviss  # noqa: E402
from rvasm import assemble  # noqa: E402
from rviss import ISS, Commit, parse_readmemh  # noqa: E402

PROGRAMS = os.path.join(ROOT, "programs")


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def machine(src):
    iss = ISS()
    iss.load_program(assemble(src))
    return iss


def run(src, max_steps=10000):
    """Assemble src (an ebreak is appended), run to halt, return the ISS."""
    iss = machine(src + "\nebreak\n")
    assert iss.run(max_steps), "did not halt"
    return iss


def regs_after(src, *names):
    iss = run(src)
    from rvasm import REGS
    return [iss.regs[REGS[n]] for n in names]


class Arithmetic(unittest.TestCase):
    def check(self, src, expected):
        (got,) = regs_after(src, "a0")
        self.assertEqual(got, expected, "%s -> %08x" % (src.strip(), got))

    def test_add_sub_wrap(self):
        self.check("li a1, 0x7fffffff\n li a2, 1\n add a0, a1, a2", 0x80000000)
        self.check("li a1, -1\n li a2, 1\n add a0, a1, a2", 0)
        self.check("li a1, 0\n li a2, 1\n sub a0, a1, a2", 0xFFFFFFFF)
        self.check("li a1, 0x80000000\n li a2, 1\n sub a0, a1, a2", 0x7FFFFFFF)
        self.check("li a1, 5\n addi a0, a1, -6", 0xFFFFFFFF)
        self.check("li a1, -1\n addi a0, a1, 2047", 2046)

    def test_logic(self):
        self.check("li a1, 0xf0f0ff00\n li a2, 0x0ff0f0f0\n and a0, a1, a2",
                   0x00F0F000)
        self.check("li a1, 0xf0f0ff00\n li a2, 0x0ff0f0f0\n or a0, a1, a2",
                   0xFFF0FFF0)
        self.check("li a1, 0xf0f0ff00\n li a2, 0x0ff0f0f0\n xor a0, a1, a2",
                   0xFF000FF0)
        # immediates are sign-extended before the operation
        self.check("li a1, 0x12345678\n andi a0, a1, -16", 0x12345670)
        self.check("li a1, 0x12345678\n ori a0, a1, -2048", 0xFFFFFE78)
        self.check("li a1, 0x12345678\n xori a0, a1, -1", 0xEDCBA987)

    def test_shifts(self):
        self.check("li a1, 0x80000001\n slli a0, a1, 31", 0x80000000)
        self.check("li a1, 0x80000000\n srli a0, a1, 31", 1)
        self.check("li a1, 0x80000000\n srai a0, a1, 31", 0xFFFFFFFF)
        self.check("li a1, 0x40000000\n srai a0, a1, 30", 1)
        # register shifts use only rs2[4:0]: 33 shifts by 1, -1 by 31
        self.check("li a1, 3\n li a2, 33\n sll a0, a1, a2", 6)
        self.check("li a1, 0x80000000\n li a2, -1\n srl a0, a1, a2", 1)
        self.check("li a1, 0x80000000\n li a2, 36\n sra a0, a1, a2", 0xF8000000)
        self.check("li a1, 7\n li a2, 32\n sll a0, a1, a2", 7)

    def test_set_less_than(self):
        self.check("li a1, -1\n li a2, 1\n slt a0, a1, a2", 1)
        self.check("li a1, -1\n li a2, 1\n sltu a0, a1, a2", 0)
        self.check("li a1, 3\n li a2, 3\n slt a0, a1, a2", 0)
        self.check("li a1, 0x80000000\n li a2, 0x7fffffff\n slt a0, a1, a2", 1)
        self.check("li a1, 0x80000000\n slti a0, a1, 0", 1)
        # sltiu compares against the sign-extended immediate as unsigned:
        # -1 becomes 0xffffffff, so everything but 0xffffffff is below it
        self.check("li a1, 0xfffffffe\n sltiu a0, a1, -1", 1)
        self.check("li a1, -1\n sltiu a0, a1, -1", 0)
        self.check("li a1, 0\n seqz a0, a1", 1)
        self.check("li a1, 5\n snez a0, a1", 1)

    def test_lui_auipc(self):
        self.check("lui a0, 0xfffff", 0xFFFFF000)
        self.check("lui a0, 0x12345", 0x12345000)
        # auipc at address 8 (after two nops)
        self.check("nop\n nop\n auipc a0, 1", 0x1008)
        self.check("nop\n auipc a0, 0xfffff", 0xFFFFF004)

    def test_x0_stays_zero(self):
        iss = machine("addi x0, x0, 5\n lui x0, 1\n jal x0, next\n"
                      "next: lw x0, 0(x0)\n ebreak")
        commits = [iss.step() for _ in range(4)]
        self.assertEqual(iss.regs[0], 0)
        self.assertTrue(all(c.rd is None for c in commits))


class Memory(unittest.TestCase):
    DATA = (".data\nd: .word 0x8070ff81, 0x11223344\n.text\n")

    def test_loads_extend(self):
        got = regs_after(self.DATA + """
            lb  a0, 0(zero)
            lbu a1, 0(zero)
            lb  a2, 1(zero)
            lbu a3, 3(zero)
            lh  a4, 0(zero)
            lhu a5, 0(zero)
            lh  a6, 2(zero)
            lw  a7, 4(zero)""", "a0", "a1", "a2", "a3", "a4", "a5", "a6",
                         "a7")
        self.assertEqual(got, [0xFFFFFF81, 0x81, 0xFFFFFFFF, 0x80, 0xFFFFFF81,
                               0xFF81, 0xFFFF8070, 0x11223344])

    def test_stores_merge_into_words(self):
        iss = run(self.DATA + """
            li t0, 0x12345678
            sb t0, 1(zero)
            sh t0, 6(zero)
            sw t0, 8(zero)""")
        self.assertEqual(iss.mem_word(0), 0x80707881)
        self.assertEqual(iss.mem_word(4), 0x56783344)
        self.assertEqual(iss.mem_word(8), 0x12345678)

    def test_store_commit_reports_width_address_and_masked_data(self):
        iss = machine("li t0, -2\n li t1, 0x203\n sb t0, 0(t1)\n"
                      " sh t0, -1(t1)\n sw t0, 1(t1)\n ebreak")
        iss.step(), iss.step()
        self.assertEqual(str(iss.step()), "00000008 00530023 sb 00000203 000000fe")
        self.assertEqual(iss.step().store, (2, 0x202, 0xFFFE))
        self.assertEqual(iss.step().store, (4, 0x204, 0xFFFFFFFE))

    def test_misaligned_uses_the_containing_lane(self):
        # Copies the current RTL (no traps until plan step 40).
        iss = run(self.DATA + """
            lw  a0, 6(zero)     # word at 4
            lh  a1, 1(zero)     # low half of word 0
            lhu a2, 3(zero)     # high half of word 0
            li  t0, 0xaabbccdd
            sw  t0, 9(zero)     # whole word at 8
            sh  t0, 13(zero)    # low half of word 12""")
        self.assertEqual(iss.regs[10:13], [0x11223344, 0xFFFFFF81, 0x8070])
        self.assertEqual(iss.mem_word(8), 0xAABBCCDD)
        self.assertEqual(iss.mem_word(12), 0x0000CCDD)

    def test_out_of_range_reads_zero_and_ignores_writes(self):
        iss = run("""
            li t0, 0x4000        # first byte past the 16 KiB data memory
            li t1, 0x5a
            sw t1, 0(t0)
            lw a0, 0(t0)
            li t2, -4
            lw a1, 0(t2)""")
        self.assertEqual(iss.regs[10:12], [0, 0])
        self.assertEqual(sum(iss.dmem), 0)

    def test_negative_offsets(self):
        (a0,) = regs_after(".data\n.word 0, 0, 77\n.text\n"
                           "li t0, 16\n lw a0, -8(t0)", "a0")
        self.assertEqual(a0, 77)


class ControlFlow(unittest.TestCase):
    def branch_taken(self, op, a, b):
        iss = run("li a1, %d\n li a2, %d\n li a0, 0\n"
                  "%s a1, a2, yes\n j done\n yes: li a0, 1\n done:" % (a, b, op))
        return iss.regs[10]

    def test_branch_conditions(self):
        cases = [
            ("beq", 5, 5, 1), ("beq", 5, 6, 0),
            ("bne", 5, 6, 1), ("bne", -1, -1, 0),
            ("blt", -1, 0, 1), ("blt", 0, -1, 0), ("blt", 3, 3, 0),
            ("bge", 3, 3, 1), ("bge", -2, -1, 0), ("bge", 0, -1, 1),
            ("bltu", 0, -1, 1), ("bltu", -1, 0, 0), ("bltu", 3, 3, 0),
            ("bgeu", -1, 0, 1), ("bgeu", 0, -1, 0), ("bgeu", 3, 3, 1),
        ]
        for op, a, b, want in cases:
            self.assertEqual(self.branch_taken(op, a, b), want,
                             "%s %d, %d" % (op, a, b))

    def test_backward_branch_loop(self):
        (a0,) = regs_after("li t0, 10\n li a0, 0\n"
                           "loop: add a0, a0, t0\n addi t0, t0, -1\n"
                           "bnez t0, loop", "a0")
        self.assertEqual(a0, 55)

    def test_jal_links_and_jumps(self):
        iss = machine("nop\n jal ra, target\n nop\n target: ebreak")
        iss.step()
        c = iss.step()
        self.assertEqual((c.rd, c.rd_val, iss.pc), (1, 8, 12))

    def test_jalr_clears_bit_0_and_links_with_old_rs1(self):
        # target = (rs1 + imm) & ~1: 13 + 0 -> 12; rd == rs1 must still
        # jump through the old value
        iss = machine("li t0, 13\n jalr t0, 0(t0)\n nop\n ebreak")
        iss.step()
        c = iss.step()
        self.assertEqual((iss.pc, c.rd, c.rd_val), (12, 5, 8))
        iss = machine("li t0, 8\n jalr zero, 5(t0)\n nop\n ebreak")
        iss.step(), iss.step()
        self.assertEqual(iss.pc, 12)

    def test_call_and_ret(self):
        (a0, ra) = regs_after("li a0, 3\n call dbl\n j end\n"
                              "dbl: add a0, a0, a0\n ret\n end:", "a0", "ra")
        self.assertEqual((a0, ra), (6, 12))


class SystemAndIllegal(unittest.TestCase):
    def test_ecall_and_ebreak_halt_with_pc_parked(self):
        for op in ("ecall", "ebreak"):
            iss = machine("li a0, 1\n %s\n li a0, 2" % op)
            self.assertTrue(iss.run(100))
            self.assertEqual((iss.pc, iss.regs[10], iss.instret), (4, 1, 1))
            # stepping again re-reports the halt and changes nothing
            c = iss.step()
            self.assertEqual((c.pc, c.rd, iss.pc, iss.instret), (4, None, 4, 1))

    def test_fence_is_a_nop(self):
        iss = run("li a0, 9\n fence\n fence rw, rw")
        self.assertEqual((iss.regs[10], iss.pc, iss.instret), (9, 12, 3))

    def test_illegal_instructions_have_no_effect(self):
        # zero word, all ones, csrrw, bad funct7, bad load/store/branch
        # funct3, jalr funct3 != 0, an ecall with a nonzero field
        illegal = [0x00000000, 0xFFFFFFFF, 0x30529073, 0x02C58533,
                   0x0005B503, 0x0005B023, 0x00B50263, 0x000510E7,
                   0x00000473, 0x4005_9513]
        src = "li a1, 1\n" + "".join(".word 0x%08x\n" % w for w in illegal)
        iss = run(src)
        self.assertEqual(iss.regs[:12], [0] * 11 + [1])
        self.assertEqual(iss.pc, 4 + 4 * len(illegal))
        self.assertEqual(sum(iss.dmem), 0)

    def test_runaway_pc_does_not_halt(self):
        iss = ISS(imem_words=4)            # all zero words: illegal
        self.assertFalse(iss.run(10))
        self.assertEqual((iss.pc, iss.instret), (40, 10))


class TraceAndFiles(unittest.TestCase):
    def test_commit_trace_lines(self):
        iss = machine(".data\n.word 0\n.text\n"
                      "li ra, 10\n sw ra, 0(zero)\n beq zero, zero, end\n"
                      "nop\n end: ebreak")
        lines = []
        iss.run(10, lambda c: lines.append(str(c)))
        self.assertEqual(lines, [
            "00000000 00a00093 x1 0000000a",
            "00000004 00102023 sw 00000000 0000000a",
            "00000008 00000463",
            "00000010 00100073",
        ])

    def test_commit_equality(self):
        self.assertEqual(Commit(4, 0x13), Commit(4, 0x13))
        self.assertNotEqual(Commit(4, 0x13, 1, 2), Commit(4, 0x13, 1, 3))

    def test_parse_readmemh(self):
        words = parse_readmemh("// header\n0000_0013 00100073 // two\n"
                               "/* block\n comment */ @10\nDEADBEEF\n@2 1\n")
        self.assertEqual(words, {0: 0x13, 1: 0x00100073, 0x10: 0xDEADBEEF,
                                 2: 1})

    def test_image_and_source_runs_agree(self):
        prog = assemble(read(os.path.join(PROGRAMS, "array_sum.s")))
        a = ISS()
        a.load_imem(parse_readmemh(prog.text_hex("t")))
        a.load_dmem(parse_readmemh(prog.data_hex("d")))
        b = ISS()
        b.load_program(prog)
        ta, tb = [], []
        a.run(1000, ta.append)
        b.run(1000, tb.append)
        self.assertEqual(ta, tb)
        self.assertEqual((a.regs, a.dmem), (b.regs, b.dmem))

    def test_expect_checker_reports_each_mismatch(self):
        iss = run("li a0, 5")
        checks, errors = iss.check_expect(
            "pc 00000004\nx10 5  # ok\nx11 1\nmem 0 7\nmem 2 0\nbogus\n", "e")
        self.assertEqual(checks, 6)
        self.assertEqual(errors, [
            "e:3: x11=00000000, expected 00000001",
            "e:4: mem[00000000]=00000000, expected 00000007",
            "e:5: bad mem address 00000002",
            'e:6: cannot parse "bogus"',
        ])

    def test_dump_round_trips_through_expect(self):
        iss = run("li a0, -1\n li s11, 0x1234")
        checks, errors = iss.check_expect(iss.dump("x"))
        self.assertEqual((checks, errors), (32, []))


class Programs(unittest.TestCase):
    """Every programs/*.s must meet its hand-written .expect on the ISS,
    with the same instruction counts the RTL reports."""

    INSTRET = {"sum": 37, "array_sum": 24, "arith": 36, "loadstore": 40,
               "loops": 3781, "calls": 23113, "hello": 1549}

    def test_all_programs(self):
        names = sorted(f[:-2] for f in os.listdir(PROGRAMS) if f.endswith(".s"))
        self.assertTrue(set(self.INSTRET) <= set(names))
        for name in names:
            with self.subTest(program=name):
                iss = ISS()
                rviss.load_file(iss, os.path.join(PROGRAMS, name + ".s"))
                self.assertTrue(iss.run(100000))
                expect = read(os.path.join(PROGRAMS, name + ".expect"))
                checks, errors = iss.check_expect(expect, name + ".expect")
                self.assertEqual(errors, [])
                self.assertGreater(checks, 0)
                if name in self.INSTRET:
                    self.assertEqual(iss.instret, self.INSTRET[name])


class Console(unittest.TestCase):
    """Stores to CONSOLE (0x10000000) print their low byte."""

    def test_stores_of_every_width_print_the_low_byte(self):
        iss = run("li s0, 0x10000000\n li t0, 0x12345648\n"
                  "sb t0, 0(s0)\n sh t0, 0(s0)\n sw t0, 0(s0)\n"
                  "li t0, 'i'\n sb t0, 0(s0)\n")
        self.assertEqual(bytes(iss.console), b"HHHi")

    def test_console_is_not_memory(self):
        iss = run("li s0, 0x10000000\n li t0, 'x'\n sb t0, 0(s0)\n"
                  "lw a0, 0(s0)\n sb t0, 1(s0)\n sb t0, -4(s0)\n")
        self.assertEqual(iss.regs[10], 0)          # loads read 0
        self.assertEqual(bytes(iss.console), b"x")  # only the exact address
        self.assertEqual(sum(iss.dmem), 0)          # RAM untouched

    def test_hello_program(self):
        iss = ISS()
        rviss.load_file(iss, os.path.join(PROGRAMS, "hello.s"))
        self.assertTrue(iss.run(100000))
        with open(os.path.join(PROGRAMS, "hello.console"), "rb") as f:
            self.assertEqual(bytes(iss.console), f.read())


class CommandLine(unittest.TestCase):
    def test_console_option_and_default_printing(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "p.s")
            with open(src, "w") as f:
                f.write("li s0, 0x10000000\n li t0, 'o'\n sb t0, 0(s0)\n"
                        "li t0, 10\n sb t0, 0(s0)\n ebreak\n")
            out_file = os.path.join(d, "c")
            status, out = self.run_main(src, "--quiet", "--console", out_file)
            self.assertEqual(status, 0)
            with open(out_file, "rb") as f:
                self.assertEqual(f.read(), b"o\n")
            self.assertNotIn("console:", out)
            status, out = self.run_main(src, "--quiet")
            self.assertIn("console: o\n", out)

    def run_main(self, *args):
        out = io.StringIO()
        with redirect_stdout(out):
            status = rviss.main(list(args))
        return status, out.getvalue()

    def test_trace_dump_and_expect(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "p.s")
            with open(src, "w") as f:
                f.write("li a0, 7\n ebreak\n")
            exp = os.path.join(d, "p.expect")
            with open(exp, "w") as f:
                f.write("x10 7\npc 4\n")
            trace, dump = os.path.join(d, "t"), os.path.join(d, "s")
            status, out = self.run_main(src, "--quiet", "--expect", exp,
                                        "--trace", trace, "--dump", dump)
            self.assertEqual(status, 0, out)
            self.assertIn("PASS rviss", out)
            self.assertEqual(read(trace),
                             "00000000 00700513 x10 00000007\n"
                             "00000004 00100073\n")
            self.assertIn("x10 00000007\n", read(dump))

            with open(exp, "w") as f:
                f.write("x10 8\n")
            status, out = self.run_main(src, "--quiet", "--expect", exp)
            self.assertEqual(status, 1)
            self.assertIn("x10=00000007, expected 00000008", out)

    def test_no_halt_fails(self):
        with tempfile.TemporaryDirectory() as d:
            src = os.path.join(d, "spin.s")
            with open(src, "w") as f:
                f.write("loop: j loop\n")
            status, out = self.run_main(src, "--quiet", "--max-steps", "50")
            self.assertEqual(status, 1)
            self.assertIn("no ECALL/EBREAK within 50", out)


if __name__ == "__main__":
    unittest.main()
