#!/usr/bin/env python3
"""rviss: a golden-model instruction set simulator for rv32i-core.

Usage:
    python3 tools/rviss.py prog.s|prog.hex [--dmem prog.dmem]
                           [--max-steps N] [--trace FILE] [--dump FILE]
                           [--expect FILE] [--console FILE] [--quiet]

The ISS executes one RV32I instruction per step, written straight from the
ISA spec rather than from the RTL, so the two can be compared. It models
the same system as tb/tb_core_run.sv:

    - separate instruction and data memories (Harvard), both starting at
      address 0, 4096 words (16 KiB) each by default, zero-initialised;
    - instruction fetch past the end of imem reads 0 (an illegal word);
    - data accesses past the end of dmem read 0 and ignore writes;
    - ECALL and EBREAK halt the machine with the pc left on them;
    - FENCE is a NOP;
    - a store of any width to CONSOLE (0x10000000) sends its low byte to
      the console (--console FILE, or printed after the run). The address
      is past the end of dmem, so loads from it read 0.

Two corners of the current RTL are not spec behaviour yet, and the ISS
copies them on purpose so lockstep comparison stays exact until the core
gets traps (plan step 40):

    - an illegal instruction has no effect and the pc moves on by 4;
    - a misaligned load/store uses the naturally aligned lane that
      contains it (a word access ignores addr[1:0], a halfword access
      ignores addr[0]).

Input is either assembly (.s, assembled in-process with tools/rvasm.py)
or $readmemh images (.hex for instructions, --dmem for data), the same
files the RTL loads.

Commit trace (--trace): one line per executed instruction, including the
final ECALL/EBREAK, in the format the RTL testbench also writes:

    <pc> <instr>[ x<rd> <value>][ s<b|h|w> <addr> <data>]

All numbers are 8-digit lower-case hex. `x<rd>` is present when the
instruction writes a register other than x0; `sb/sh/sw` when it stores
(data masked to the store width). Example:

    00000010 00a12023 sw 00000200 00000037
    00000014 00100093 x1 00000001

--dump and --expect use tb_core_run's expectation-file format
(`pc <hex>`, `x<n> <hex>`, `mem <addr> <hex>`, `#` comments).
"""

import argparse
import os
import re
import sys

MASK32 = 0xFFFFFFFF
DEFAULT_WORDS = 4096          # both memories: 4096 words = 16 KiB

OP_LUI, OP_AUIPC, OP_JAL, OP_JALR = 0x37, 0x17, 0x6F, 0x67
OP_BRANCH, OP_LOAD, OP_STORE = 0x63, 0x03, 0x23
OP_IMM, OP_REG, OP_FENCE, OP_SYSTEM = 0x13, 0x33, 0x0F, 0x73
ECALL, EBREAK = 0x00000073, 0x00100073
CONSOLE = 0x10000000          # memory-mapped console (store-only)


class ISSError(Exception):
    """Bad input (unreadable image, malformed expectation file, ...)."""


def sext(value, bits):
    """Sign-extend the low `bits` bits of value to a Python int."""
    value &= (1 << bits) - 1
    return value - (1 << bits) if value >> (bits - 1) else value


def signed32(value):
    return sext(value, 32)


# ---------------------------------------------------------------------------
# Immediates, written out from the spec's bit layouts

def imm_i(ins):
    return sext(ins >> 20, 12)


def imm_s(ins):
    return sext(((ins >> 25) << 5) | ((ins >> 7) & 0x1F), 12)


def imm_b(ins):
    return sext((((ins >> 31) & 1) << 12) | (((ins >> 7) & 1) << 11)
                | (((ins >> 25) & 0x3F) << 5) | (((ins >> 8) & 0xF) << 1), 13)


def imm_u(ins):
    return ins & 0xFFFFF000


def imm_j(ins):
    return sext((((ins >> 31) & 1) << 20) | (((ins >> 12) & 0xFF) << 12)
                | (((ins >> 20) & 1) << 11) | (((ins >> 21) & 0x3FF) << 1), 21)


# ---------------------------------------------------------------------------
# One retired instruction

class Commit:
    """What one instruction did: the unit of the commit trace."""

    __slots__ = ("pc", "instr", "rd", "rd_val", "store")

    def __init__(self, pc, instr, rd=None, rd_val=None, store=None):
        self.pc, self.instr = pc, instr
        self.rd, self.rd_val = rd, rd_val      # rd is None if nothing written
        self.store = store                     # (width 1/2/4, addr, data)

    def __str__(self):
        s = "%08x %08x" % (self.pc, self.instr)
        if self.rd is not None:
            s += " x%d %08x" % (self.rd, self.rd_val)
        if self.store is not None:
            width, addr, data = self.store
            s += " s%s %08x %08x" % ({1: "b", 2: "h", 4: "w"}[width], addr, data)
        return s

    def __eq__(self, other):
        return isinstance(other, Commit) and str(self) == str(other)

    def __repr__(self):
        return "Commit(%s)" % self


# ---------------------------------------------------------------------------
# The machine

class ISS:
    def __init__(self, imem_words=DEFAULT_WORDS, dmem_words=DEFAULT_WORDS):
        self.imem = [0] * imem_words
        self.dmem = [0] * dmem_words           # 32-bit words, little-endian
        self.regs = [0] * 32
        self.pc = 0
        self.halted = False
        self.instret = 0                        # instructions before the halt
        self.console = bytearray()              # bytes stored to CONSOLE

    # -- loading -------------------------------------------------------------
    @staticmethod
    def _store_words(mem, words, what):
        for wa, w in words.items():
            if not 0 <= wa < len(mem):
                raise ISSError("%s word address 0x%x past the end (%d words)"
                               % (what, wa, len(mem)))
            mem[wa] = w & MASK32

    def load_imem(self, words):
        """words: list (from word 0) or dict word address -> value."""
        if isinstance(words, list):
            words = dict(enumerate(words))
        self._store_words(self.imem, words, "imem")

    def load_dmem(self, words):
        if isinstance(words, list):
            words = dict(enumerate(words))
        self._store_words(self.dmem, words, "dmem")

    def load_program(self, prog):
        """Load an rvasm.Program (text and data sections)."""
        self.load_imem({a >> 2: w for a, w, _ in prog.text})
        self.load_dmem(prog.data_words())

    # -- register and memory access -----------------------------------------
    def x(self, r):
        return self.regs[r]

    def set_x(self, r, value):
        if r:
            self.regs[r] = value & MASK32

    def mem_word(self, addr):
        wa = (addr & MASK32) >> 2
        return self.dmem[wa] if wa < len(self.dmem) else 0

    def load(self, addr, funct3):
        word = self.mem_word(addr)
        off = addr & 3
        if funct3 & 3 == 0:                      # lb / lbu
            v = (word >> (8 * off)) & 0xFF
            return v if funct3 & 4 else sext(v, 8) & MASK32
        if funct3 & 3 == 1:                      # lh / lhu: lane from addr[1]
            v = (word >> (16 * (off >> 1))) & 0xFFFF
            return v if funct3 & 4 else sext(v, 16) & MASK32
        return word                              # lw

    def store(self, addr, value, width):
        """Write `width` bytes; returns the data actually stored."""
        if (addr & MASK32) == CONSOLE:          # console: low byte is a char
            self.console.append(value & 0xFF)
        wa = (addr & MASK32) >> 2
        if width == 4:
            shift, mask = 0, MASK32
        elif width == 2:
            shift, mask = 16 * ((addr >> 1) & 1), 0xFFFF
        else:
            shift, mask = 8 * (addr & 3), 0xFF
        data = value & mask
        if wa < len(self.dmem):
            old = self.dmem[wa]
            self.dmem[wa] = (old & ~(mask << shift) & MASK32) | (data << shift)
        return data

    def fetch(self, pc):
        wa = pc >> 2
        return self.imem[wa] if wa < len(self.imem) else 0

    # -- execution -----------------------------------------------------------
    def step(self):
        """Execute one instruction and return its Commit.

        Stepping a halted machine re-reports the halting instruction and
        changes nothing, like the RTL parked on ECALL/EBREAK."""
        pc = self.pc
        ins = self.fetch(pc)
        opcode = ins & 0x7F
        rd = (ins >> 7) & 0x1F
        f3 = (ins >> 12) & 7
        rs1 = self.regs[(ins >> 15) & 0x1F]
        rs2 = self.regs[(ins >> 20) & 0x1F]
        f7 = ins >> 25
        next_pc = (pc + 4) & MASK32
        result = None                           # value for rd, if written
        stored = None

        if opcode == OP_LUI:
            result = imm_u(ins)
        elif opcode == OP_AUIPC:
            result = pc + imm_u(ins)
        elif opcode == OP_JAL:
            result = pc + 4
            next_pc = (pc + imm_j(ins)) & MASK32
        elif opcode == OP_JALR and f3 == 0:
            result = pc + 4
            next_pc = (rs1 + imm_i(ins)) & MASK32 & ~1
        elif opcode == OP_BRANCH and f3 not in (2, 3):
            a, b = signed32(rs1), signed32(rs2)
            taken = {0: rs1 == rs2, 1: rs1 != rs2, 4: a < b, 5: a >= b,
                     6: rs1 < rs2, 7: rs1 >= rs2}[f3]
            if taken:
                next_pc = (pc + imm_b(ins)) & MASK32
        elif opcode == OP_LOAD and f3 in (0, 1, 2, 4, 5):
            result = self.load((rs1 + imm_i(ins)) & MASK32, f3)
        elif opcode == OP_STORE and f3 in (0, 1, 2):
            addr = (rs1 + imm_s(ins)) & MASK32
            width = 1 << f3
            stored = (width, addr, self.store(addr, rs2, width))
        elif opcode == OP_IMM and self._valid_op_imm(f3, f7):
            result = self.alu(f3, f7 == 0x20 and f3 == 5, rs1,
                              imm_i(ins) & MASK32, shamt=(ins >> 20) & 0x1F)
        elif opcode == OP_REG and self._valid_op(f3, f7):
            result = self.alu(f3, f7 == 0x20, rs1, rs2, shamt=rs2 & 0x1F)
        elif opcode == OP_FENCE and f3 == 0:
            pass
        elif opcode == OP_SYSTEM and ins in (ECALL, EBREAK):
            self.halted = True
            return Commit(pc, ins)
        # anything else is illegal: no effect, pc + 4 (see module docstring)

        commit = Commit(pc, ins, store=stored)
        if result is not None and rd != 0:
            self.regs[rd] = result & MASK32
            commit.rd, commit.rd_val = rd, self.regs[rd]
        self.pc = next_pc
        self.instret += 1
        return commit

    @staticmethod
    def _valid_op_imm(f3, f7):
        if f3 == 1:
            return f7 == 0                      # slli
        if f3 == 5:
            return f7 in (0, 0x20)              # srli / srai
        return True

    @staticmethod
    def _valid_op(f3, f7):
        if f7 == 0x20:
            return f3 in (0, 5)                 # sub / sra
        return f7 == 0

    @staticmethod
    def alu(f3, alt, a, b, shamt):
        """OP / OP-IMM result. `alt` selects SUB (f3=0, OP only) or SRA."""
        if f3 == 0:
            return a - b if alt else a + b
        if f3 == 1:
            return a << shamt
        if f3 == 2:
            return int(signed32(a) < signed32(b))
        if f3 == 3:
            return int(a < b)
        if f3 == 4:
            return a ^ b
        if f3 == 5:
            return signed32(a) >> shamt if alt else a >> shamt
        if f3 == 6:
            return a | b
        return a & b

    def run(self, max_steps=100000, trace=None):
        """Run until ECALL/EBREAK or max_steps instructions.

        trace: optional callable taking each Commit. Returns True if the
        machine halted."""
        for _ in range(max_steps + 1):
            c = self.step()
            if trace:
                trace(c)
            if self.halted:
                return True
            if self.instret >= max_steps:
                break
        return False

    # -- final state ---------------------------------------------------------
    def dump(self, title=None):
        lines = ["# final state of %s" % title] if title else []
        lines.append("pc %08x" % self.pc)
        lines += ["x%d %08x" % (r, self.regs[r]) for r in range(1, 32)]
        return "\n".join(lines) + "\n"

    def check_expect(self, text, name="expect"):
        """Check tb_core_run expectation-file text; returns (checks, errors)."""
        checks, errors = 0, []
        for lineno, raw in enumerate(text.splitlines(), 1):
            body = raw.split("#", 1)[0].strip()
            if not body:
                continue
            checks += 1
            where = "%s:%d" % (name, lineno)
            m = re.fullmatch(r"x(\d+)\s+([0-9a-fA-F_]+)", body)
            if m and 1 <= int(m.group(1)) <= 31:
                r, v = int(m.group(1)), _hex(m.group(2))
                if self.regs[r] != v:
                    errors.append("%s: x%d=%08x, expected %08x"
                                  % (where, r, self.regs[r], v))
                continue
            m = re.fullmatch(r"pc\s+([0-9a-fA-F_]+)", body)
            if m:
                v = _hex(m.group(1))
                if self.pc != v:
                    errors.append("%s: pc=%08x, expected %08x"
                                  % (where, self.pc, v))
                continue
            m = re.fullmatch(r"mem\s+([0-9a-fA-F_]+)\s+([0-9a-fA-F_]+)", body)
            if m:
                a, v = _hex(m.group(1)), _hex(m.group(2))
                if a % 4 or a // 4 >= len(self.dmem):
                    errors.append("%s: bad mem address %08x" % (where, a))
                elif self.mem_word(a) != v:
                    errors.append("%s: mem[%08x]=%08x, expected %08x"
                                  % (where, a, self.mem_word(a), v))
                continue
            errors.append('%s: cannot parse "%s"' % (where, body))
        return checks, errors


def _hex(text):
    return int(text.replace("_", ""), 16)


# ---------------------------------------------------------------------------
# $readmemh images

def parse_readmemh(text):
    """Parse a $readmemh image into {word address: value}.

    Supports hex words (with `_` separators), `@<hex>` address records and
    `//` and `/* */` comments, which is what rvasm writes and what the
    hand-made images in tb/data use."""
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    words, addr = {}, 0
    for lineno, line in enumerate(text.splitlines(), 1):
        for tok in line.split("//", 1)[0].split():
            try:
                if tok.startswith("@"):
                    addr = int(tok[1:], 16)
                    continue
                words[addr] = int(tok.replace("_", ""), 16) & MASK32
            except ValueError:
                raise ISSError("line %d: bad $readmemh token %r" % (lineno, tok))
            addr += 1
    return words


def read_text(path):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except OSError as e:
        raise ISSError("cannot read %s: %s" % (path, e.strerror))


def load_file(iss, path, dmem=None):
    """Load a .s source (assembled with rvasm) or a .hex image (+ dmem)."""
    if path.endswith(".s"):
        sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
        import rvasm
        try:
            iss.load_program(rvasm.assemble(read_text(path)))
        except rvasm.AsmError as e:
            raise ISSError("%s: %s" % (path, e))
    else:
        iss.load_imem(parse_readmemh(read_text(path)))
    if dmem:
        iss.load_dmem(parse_readmemh(read_text(dmem)))


def main(argv=None):
    ap = argparse.ArgumentParser(description="RV32I golden-model ISS")
    ap.add_argument("program", help=".s source or $readmemh .hex image")
    ap.add_argument("--dmem", help="initial data memory image")
    ap.add_argument("--max-steps", type=int, default=100000)
    ap.add_argument("--trace", help="write the commit trace here")
    ap.add_argument("--dump", help="write the final state here")
    ap.add_argument("--expect", help="check the final state against this")
    ap.add_argument("--console", help="write the console output here "
                    "(default: print it)")
    ap.add_argument("--quiet", action="store_true",
                    help="do not print the register table")
    args = ap.parse_args(argv)

    iss = ISS()
    try:
        load_file(iss, args.program, args.dmem)
        expect = read_text(args.expect) if args.expect else None
    except ISSError as e:
        print("rviss: %s" % e, file=sys.stderr)
        return 2

    tf = open(args.trace, "w", encoding="utf-8", newline="\n") \
        if args.trace else None
    try:
        halted = iss.run(args.max_steps,
                         (lambda c: tf.write("%s\n" % c)) if tf else None)
    finally:
        if tf:
            tf.close()

    status = 0
    if halted:
        print("rviss: %s halted at pc=%08x after %d instructions"
              % (args.program, iss.pc, iss.instret))
    else:
        print("FAIL %s: no ECALL/EBREAK within %d instructions (pc=%08x)"
              % (args.program, args.max_steps, iss.pc))
        status = 1
    if args.console:
        with open(args.console, "wb") as f:
            f.write(bytes(iss.console))
    elif iss.console:
        for line in iss.console.decode("latin-1").splitlines():
            print("console: %s" % line)
    if not args.quiet:
        for r in range(0, 32, 4):
            print("  " + "   ".join("x%-2d %08x" % (k, iss.regs[k])
                                    for k in range(r, r + 4)))
    if args.dump:
        with open(args.dump, "w", encoding="utf-8", newline="\n") as f:
            f.write(iss.dump(args.program))
    if expect is not None:
        checks, errors = iss.check_expect(expect, args.expect)
        for e in errors:
            print("FAIL %s" % e)
        if errors:
            status = 1
        elif status == 0:
            print("PASS rviss %s (%d checks)" % (args.program, checks))
    return status


if __name__ == "__main__":
    sys.exit(main())
