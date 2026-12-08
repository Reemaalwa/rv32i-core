#!/usr/bin/env python3
"""rvasm: a small two-pass RV32I assembler for the rv32i-core test programs.

Usage:
    python3 tools/rvasm.py prog.s [-o prog.hex] [--dmem prog.dmem]

The core has separate instruction and data memories, both starting at
address 0 (a Harvard layout), so the assembler keeps two sections:

    .text   instructions (and .word data), written to the -o file
    .data   initialised data, written to the --dmem file

Both outputs are $readmemh images of 32-bit words. The .hex file has one
word per line with the address and source line as a comment. The .dmem
file uses @<word address> records for each block of data. A program with
no .data section still gets a .dmem file (a single zero word at address 0,
which changes nothing), so build rules can always pass it to the core.

Syntax
    label:  mnemonic  op1, op2, ...    # comment (also // and ;)
    registers   x0-x31 or ABI names (zero ra sp gp tp t0-t6 s0-s11 fp a0-a7)
    memory      lw rd, off(rs1) / sw rs2, off(rs1); the offset may be omitted
    numbers     123, -7, 0x7f, 0b101, 0o17, 'A'
    expressions + - * / % << >> & | ^ ~ ( ), symbols, '.' (current address),
                %hi(expr) and %lo(expr) (lui/addi split with rounding)
    targets     branch and jump operands are addresses (usually labels);
                the assembler turns them into pc-relative offsets

Directives
    .text .data            switch section
    .org addr              move forward to addr in the current section
    .align n               align to 2**n bytes (nop-padded in .text)
    .word/.half/.byte e,.. data of each width (little-endian)
    .space n / .zero n     n zero bytes
    .ascii "s" / .asciz "s" / .string "s"
    .equ name, e / .set name, e
    .globl .global .section .option   accepted and ignored

Pseudo-instructions
    nop  li  la  mv  not  neg  seqz  snez  sltz  sgtz
    j  jal label  jr  jalr rs  ret  call  tail
    beqz bnez blez bgez bltz bgtz  bgt ble bgtu bleu
    `li` takes 1 instruction when the value is a constant known at that
    point (fits in 12 bits, or is a multiple of 4096), otherwise lui+addi.
    `la` loads the absolute address with lui+addi (the memories are
    separate, so pc-relative auipc addressing would not reach .data).
    `call`/`tail` use auipc+jalr through ra / t1.
"""

import argparse
import os
import re
import sys

# --------------------------------------------------------------------------
# Registers

ABI_NAMES = (["zero", "ra", "sp", "gp", "tp", "t0", "t1", "t2", "s0", "s1"]
             + ["a%d" % i for i in range(8)]
             + ["s%d" % i for i in range(2, 12)]
             + ["t%d" % i for i in range(3, 7)])
REGS = {name: i for i, name in enumerate(ABI_NAMES)}
REGS.update({"x%d" % i: i for i in range(32)})
REGS["fp"] = 8

# --------------------------------------------------------------------------
# Instruction tables: mnemonic -> (format, opcode, funct3, funct7)

OP_LUI, OP_AUIPC, OP_JAL, OP_JALR = 0x37, 0x17, 0x6F, 0x67
OP_BRANCH, OP_LOAD, OP_STORE = 0x63, 0x03, 0x23
OP_IMM, OP_REG, OP_FENCE, OP_SYSTEM = 0x13, 0x33, 0x0F, 0x73

R_TYPE = {  # name: (funct3, funct7)
    "add": (0, 0x00), "sub": (0, 0x20), "sll": (1, 0x00), "slt": (2, 0x00),
    "sltu": (3, 0x00), "xor": (4, 0x00), "srl": (5, 0x00), "sra": (5, 0x20),
    "or": (6, 0x00), "and": (7, 0x00),
}
I_ALU = {"addi": 0, "slti": 2, "sltiu": 3, "xori": 4, "ori": 6, "andi": 7}
I_SHIFT = {"slli": (1, 0x00), "srli": (5, 0x00), "srai": (5, 0x20)}
LOADS = {"lb": 0, "lh": 1, "lw": 2, "lbu": 4, "lhu": 5}
STORES = {"sb": 0, "sh": 1, "sw": 2}
BRANCHES = {"beq": 0, "bne": 1, "blt": 4, "bge": 5, "bltu": 6, "bgeu": 7}

# Branch pseudo-ops: name -> (real op, swap operands)
BRANCH_SWAP = {"bgt": ("blt", True), "ble": ("bge", True),
               "bgtu": ("bltu", True), "bleu": ("bgeu", True)}
# Compare-with-zero branches: name -> (real op, zero is first operand)
BRANCH_ZERO = {"beqz": ("beq", False), "bnez": ("bne", False),
               "blez": ("bge", True), "bgez": ("bge", False),
               "bltz": ("blt", False), "bgtz": ("blt", True)}

NOP = 0x00000013


class AsmError(Exception):
    """An assembly error, tagged with the source line when known."""

    def __init__(self, msg, lineno=None, line=None):
        self.msg, self.lineno, self.line = msg, lineno, line
        where = "line %d: " % lineno if lineno else ""
        text = "\n    %s" % line.strip() if line else ""
        super().__init__(where + msg + text)


# --------------------------------------------------------------------------
# Field encoders (shared with the unit tests)

def _check_reg(r):
    if not 0 <= r < 32:
        raise AsmError("bad register number %d" % r)
    return r


def enc_r(funct7, rs2, rs1, funct3, rd, opcode):
    return ((funct7 << 25) | (_check_reg(rs2) << 20) | (_check_reg(rs1) << 15)
            | (funct3 << 12) | (_check_reg(rd) << 7) | opcode)


def fits_signed(value, bits):
    return -(1 << (bits - 1)) <= value < (1 << (bits - 1))


def enc_i(imm, rs1, funct3, rd, opcode):
    if not fits_signed(imm, 12):
        raise AsmError("immediate %d does not fit in 12 signed bits" % imm)
    return ((imm & 0xFFF) << 20) | (_check_reg(rs1) << 15) | (funct3 << 12) \
        | (_check_reg(rd) << 7) | opcode


def enc_s(imm, rs2, rs1, funct3, opcode=OP_STORE):
    if not fits_signed(imm, 12):
        raise AsmError("offset %d does not fit in 12 signed bits" % imm)
    imm &= 0xFFF
    return ((imm >> 5) << 25) | (_check_reg(rs2) << 20) | (_check_reg(rs1) << 15) \
        | (funct3 << 12) | ((imm & 0x1F) << 7) | opcode


def enc_b(offset, rs2, rs1, funct3, opcode=OP_BRANCH):
    if offset % 2:
        raise AsmError("branch offset %d is odd" % offset)
    if not fits_signed(offset, 13):
        raise AsmError("branch target out of range (offset %d)" % offset)
    o = offset & 0x1FFF
    return (((o >> 12) & 1) << 31) | (((o >> 5) & 0x3F) << 25) \
        | (_check_reg(rs2) << 20) | (_check_reg(rs1) << 15) | (funct3 << 12) \
        | (((o >> 1) & 0xF) << 8) | (((o >> 11) & 1) << 7) | opcode


def enc_u(imm20, rd, opcode):
    if not -(1 << 19) <= imm20 < (1 << 20):
        raise AsmError("upper immediate %d does not fit in 20 bits" % imm20)
    return ((imm20 & 0xFFFFF) << 12) | (_check_reg(rd) << 7) | opcode


def enc_j(offset, rd, opcode=OP_JAL):
    if offset % 2:
        raise AsmError("jump offset %d is odd" % offset)
    if not fits_signed(offset, 21):
        raise AsmError("jump target out of range (offset %d)" % offset)
    o = offset & 0x1FFFFF
    return (((o >> 20) & 1) << 31) | (((o >> 1) & 0x3FF) << 21) \
        | (((o >> 11) & 1) << 20) | (((o >> 12) & 0xFF) << 12) \
        | (_check_reg(rd) << 7) | opcode


def hi20(value):
    """Upper part for a lui/addi (or auipc/addi) pair: (v + 0x800) >> 12."""
    return ((value + 0x800) >> 12) & 0xFFFFF


def lo12(value):
    """Sign-extended low 12 bits; hi20(v) << 12 + lo12(v) == v (mod 2**32)."""
    low = value & 0xFFF
    return low - 0x1000 if low & 0x800 else low


# --------------------------------------------------------------------------
# Expressions

_TOKEN = re.compile(r"""
    \s*(?:
      (?P<num>0[xX][0-9a-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|[0-9][0-9_]*)
    | (?P<chr>'(?:\\.|[^\\'])')
    | (?P<rel>%(?:hi|lo))
    | (?P<sym>[A-Za-z_.$][A-Za-z0-9_.$]*)
    | (?P<op><<|>>|[-+*/%&|^~()])
    )""", re.VERBOSE)

_ESCAPES = {"n": "\n", "t": "\t", "r": "\r", "0": "\0", "\\": "\\",
            "'": "'", '"': '"'}


class Unresolved(Exception):
    """Raised while sizing when an expression uses a not-yet-known symbol."""


def _div(a, b):
    """Integer division truncating toward zero, like C and the M extension."""
    q = abs(a) // abs(b)
    return q if (a < 0) == (b < 0) else -q


class _Expr:
    def __init__(self, text, symbols, dot):
        self.text, self.symbols, self.dot = text, symbols, dot
        self.toks, pos = [], 0
        text = text.rstrip()
        while pos < len(text):
            m = _TOKEN.match(text, pos)
            if not m or m.end() == pos:
                raise AsmError("bad expression %r" % self.text)
            self.toks.append((m.lastgroup, m.group(m.lastgroup)))
            pos = m.end()
        self.i = 0

    def peek(self):
        return self.toks[self.i] if self.i < len(self.toks) else (None, None)

    def take(self, value=None):
        tok = self.peek()
        if tok[0] is None or (value is not None and tok[1] != value):
            raise AsmError("bad expression %r" % self.text)
        self.i += 1
        return tok

    def parse(self):
        v = self.binary(0)
        if self.i != len(self.toks):
            raise AsmError("bad expression %r" % self.text)
        return v

    LEVELS = [("|",), ("^",), ("&",), ("<<", ">>"), ("+", "-"), ("*", "/", "%")]

    def binary(self, level):
        if level == len(self.LEVELS):
            return self.unary()
        v = self.binary(level + 1)
        while self.peek()[0] == "op" and self.peek()[1] in self.LEVELS[level]:
            op = self.take()[1]
            w = self.binary(level + 1)
            if op in ("/", "%") and w == 0:
                raise AsmError("division by zero in %r" % self.text)
            v = {"|": lambda a, b: a | b, "^": lambda a, b: a ^ b,
                 "&": lambda a, b: a & b, "<<": lambda a, b: a << b,
                 ">>": lambda a, b: a >> b, "+": lambda a, b: a + b,
                 "-": lambda a, b: a - b, "*": lambda a, b: a * b,
                 "/": _div, "%": lambda a, b: a - b * _div(a, b)}[op](v, w)
        return v

    def unary(self):
        kind, val = self.peek()
        if kind == "op" and val in "-+~":
            self.take()
            v = self.unary()
            return {"-": -v, "+": v, "~": ~v}[val]
        if kind == "op" and val == "(":
            self.take()
            v = self.binary(0)
            self.take(")")
            return v
        if kind == "rel":
            self.take()
            self.take("(")
            v = self.binary(0)
            self.take(")")
            return hi20(v) if val == "%hi" else lo12(v)
        if kind == "num":
            self.take()
            digits = val.replace("_", "")
            base = 0 if digits[:2].lower() in ("0x", "0b", "0o") else 10
            return int(digits, base)
        if kind == "chr":
            self.take()
            body = val[1:-1]
            if body.startswith("\\"):
                if body[1] not in _ESCAPES:
                    raise AsmError("unknown escape %r" % val)
                return ord(_ESCAPES[body[1]])
            return ord(body)
        if kind == "sym":
            self.take()
            if val == ".":
                return self.dot
            if val in self.symbols:
                return self.symbols[val]
            raise Unresolved(val)
        raise AsmError("bad expression %r" % self.text)


def eval_expr(text, symbols, dot=0):
    """Evaluate an expression; raises Unresolved for unknown symbols."""
    return _Expr(text, symbols, dot).parse()


# --------------------------------------------------------------------------
# Source parsing

def strip_comment(line):
    """Remove # // ; comments, ignoring those inside quotes."""
    out, quote, i = [], None, 0
    while i < len(line):
        c = line[i]
        if quote:
            out.append(c)
            if c == "\\" and i + 1 < len(line):
                out.append(line[i + 1])
                i += 1
            elif c == quote:
                quote = None
        elif c in "\"'":
            quote = c
            out.append(c)
        elif c in "#;" or line.startswith("//", i):
            break
        else:
            out.append(c)
        i += 1
    return "".join(out).strip()


def split_operands(text):
    """Split on commas outside quotes and parentheses."""
    ops, cur, depth, quote, i = [], [], 0, None, 0
    while i < len(text):
        c = text[i]
        if quote:
            cur.append(c)
            if c == "\\" and i + 1 < len(text):
                cur.append(text[i + 1])
                i += 1
            elif c == quote:
                quote = None
        elif c in "\"'":
            quote = c
            cur.append(c)
        elif c == "(":
            depth += 1
            cur.append(c)
        elif c == ")":
            depth -= 1
            cur.append(c)
        elif c == "," and depth == 0:
            ops.append("".join(cur).strip())
            cur = []
        else:
            cur.append(c)
        i += 1
    last = "".join(cur).strip()
    if last or ops:
        ops.append(last)
    if any(o == "" for o in ops):
        raise AsmError("empty operand")
    return ops


def parse_string(text):
    m = re.fullmatch(r'"((?:\\.|[^\\"])*)"', text.strip())
    if not m:
        raise AsmError("expected a quoted string, got %r" % text)
    out, body, i = [], m.group(1), 0
    while i < len(body):
        if body[i] == "\\":
            if body[i + 1] not in _ESCAPES:
                raise AsmError("unknown escape \\%s" % body[i + 1])
            out.append(_ESCAPES[body[i + 1]])
            i += 2
        else:
            out.append(body[i])
            i += 1
    return "".join(out).encode("latin-1")


_LABEL = re.compile(r"\s*([A-Za-z_.$][A-Za-z0-9_.$]*)\s*:")


class Stmt:
    def __init__(self, lineno, line, section, addr, mnem, ops):
        self.lineno, self.line, self.section = lineno, line, section
        self.addr, self.mnem, self.ops = addr, mnem, ops
        self.size = 0


class Program:
    """Assembler output.

    text:    list of (address, word, source line) for the .text section
    data:    dict byte address -> byte value for the .data section
    symbols: dict name -> value (labels and .equ constants)
    """

    def __init__(self):
        self.text, self.data, self.symbols = [], {}, {}

    @property
    def words(self):
        return [w for _, w, _ in self.text]

    def text_hex(self, title=None):
        lines = ["// %s" % title] if title else []
        by_addr = {a: (w, src) for a, w, src in self.text}
        end = max(by_addr) + 4 if by_addr else 0
        for a in range(0, end, 4):
            w, src = by_addr.get(a, (0, ""))
            lines.append(("%08X  // %04x: %s" % (w, a, src)).rstrip())
        return "\n".join(lines) + "\n"

    def data_words(self):
        """Word address -> 32-bit value for every word with defined bytes."""
        words = {}
        for a, b in self.data.items():
            words[a >> 2] = words.get(a >> 2, 0) | (b << (8 * (a & 3)))
        return words

    def data_hex(self, title=None):
        lines = ["// %s" % title] if title else []
        words = self.data_words()
        if not words:
            lines.append("// no .data section: one zero word, changes nothing")
            words = {0: 0}
        prev = None
        for wa in sorted(words):
            if prev is None or wa != prev + 1:
                lines.append("@%X  // byte address 0x%x" % (wa, wa * 4))
            lines.append("%08X" % words[wa])
            prev = wa
        return "\n".join(lines) + "\n"


class Assembler:
    def __init__(self, source):
        self.source = source
        self.symbols = {}
        self.stmts = []

    # -- pass 1: labels, sizes, addresses ---------------------------------
    def pass1(self):
        loc = {"text": 0, "data": 0}
        section = "text"
        for lineno, raw in enumerate(self.source.splitlines(), 1):
            try:
                line = strip_comment(raw)
                while True:
                    m = _LABEL.match(line)
                    if not m:
                        break
                    self.define(m.group(1), loc[section])
                    line = line[m.end():].strip()
                if not line:
                    continue
                parts = line.split(None, 1)
                mnem = parts[0].lower()
                rest = parts[1] if len(parts) > 1 else ""
                if mnem in (".text", ".data"):
                    if rest:
                        raise AsmError("%s takes no operands" % mnem)
                    section = mnem[1:]
                    continue
                if mnem in (".equ", ".set"):
                    ops = split_operands(rest)
                    if len(ops) != 2:
                        raise AsmError("%s needs a name and a value" % mnem)
                    self.define(ops[0], eval_expr(ops[1], self.symbols,
                                                  loc[section]), mnem == ".set")
                    continue
                st = Stmt(lineno, raw.strip(), section, loc[section], mnem,
                          split_operands(rest) if mnem not in (
                              ".ascii", ".asciz", ".string") else [rest])
                st.size = self.size_of(st)
                self.stmts.append(st)
                loc[section] += st.size
            except Unresolved as e:
                raise AsmError("undefined symbol %r (must be defined earlier "
                               "here)" % str(e), lineno, raw)
            except AsmError as e:
                if e.lineno:
                    raise
                raise AsmError(e.msg, lineno, raw)

    def define(self, name, value, redefine=False):
        if name in REGS or name == ".":
            raise AsmError("%r is a reserved name" % name)
        if name in self.symbols and not redefine:
            raise AsmError("symbol %r defined twice" % name)
        self.symbols[name] = value

    def const(self, text, dot):
        """Value of an expression in pass 1, or None if it needs later symbols."""
        try:
            return eval_expr(text, self.symbols, dot)
        except Unresolved:
            return None

    def size_of(self, st):
        m, ops, a = st.mnem, st.ops, st.addr
        if m == ".org":
            target = eval_expr(self.one(st), self.symbols, a)
            if target < a:
                raise AsmError(".org 0x%x moves backwards (now at 0x%x)"
                               % (target, a))
            return target - a
        if m == ".align":
            n = eval_expr(self.one(st), self.symbols, a)
            if not 0 <= n <= 16:
                raise AsmError(".align %d out of range" % n)
            return -a % (1 << n)
        if m in (".word", ".half", ".byte"):
            if not ops:
                raise AsmError("%s needs at least one value" % m)
            return len(ops) * {".word": 4, ".half": 2, ".byte": 1}[m]
        if m in (".space", ".zero"):
            n = eval_expr(self.one(st), self.symbols, a)
            if n < 0:
                raise AsmError("negative size")
            return n
        if m in (".ascii", ".asciz", ".string"):
            return len(parse_string(ops[0])) + (m != ".ascii")
        if m in (".globl", ".global", ".section", ".option", ".type", ".size"):
            return 0
        if m.startswith("."):
            raise AsmError("unknown directive %s" % m)
        if st.section != "text":
            raise AsmError("instruction %r outside .text" % m)
        if a % 4:
            raise AsmError("instruction at unaligned address 0x%x" % a)
        if m in ("la", "call", "tail"):
            return 8
        if m == "li":
            if len(ops) != 2:
                raise AsmError("li needs 2 operands")
            v = self.const(ops[1], a)
            return 4 if v is not None and len(self.li_seq(v)) == 1 else 8
        return 4

    @staticmethod
    def one(st):
        if len(st.ops) != 1:
            raise AsmError("%s takes exactly one operand" % st.mnem)
        return st.ops[0]

    @staticmethod
    def li_seq(value):
        """(lui imm20 or None, addi imm or None) for loading a constant."""
        if not -(1 << 31) <= value < (1 << 32):
            raise AsmError("li value %d does not fit in 32 bits" % value)
        value &= 0xFFFFFFFF
        signed = value - (1 << 32) if value & 0x80000000 else value
        if fits_signed(signed, 12):
            return [(None, signed)]
        if value & 0xFFF == 0:
            return [(value >> 12, None)]
        return [(hi20(value), None), (None, lo12(value))]

    # -- pass 2: encoding --------------------------------------------------
    def pass2(self):
        prog = Program()
        prog.symbols = dict(self.symbols)
        for st in self.stmts:
            try:
                if st.section == "text" and not st.mnem.startswith("."):
                    words = self.encode(st)
                    if 4 * len(words) != st.size:
                        raise AsmError("internal error: size changed")
                    for k, w in enumerate(words):
                        prog.text.append((st.addr + 4 * k, w & 0xFFFFFFFF,
                                          st.line if k == 0 else "  (cont.)"))
                else:
                    self.emit_data(st, prog)
            except Unresolved as e:
                raise AsmError("undefined symbol %r" % str(e), st.lineno, st.line)
            except AsmError as e:
                if e.lineno:
                    raise
                raise AsmError(e.msg, st.lineno, st.line)
        return prog

    def value(self, text, st):
        return eval_expr(text, self.symbols, st.addr)

    def emit_data(self, st, prog):
        m, a = st.mnem, st.addr
        if m in (".word", ".half", ".byte"):
            n = {".word": 4, ".half": 2, ".byte": 1}[m]
            raw = b""
            for op in st.ops:
                v = self.value(op, st)
                if not -(1 << (8 * n - 1)) <= v < (1 << (8 * n)):
                    raise AsmError("value %d does not fit in %s" % (v, m))
                raw += (v & ((1 << (8 * n)) - 1)).to_bytes(n, "little")
        elif m in (".ascii", ".asciz", ".string"):
            raw = parse_string(st.ops[0]) + (b"" if m == ".ascii" else b"\0")
        elif m == ".align" and st.section == "text" and st.size % 4 == 0:
            for k in range(st.size // 4):
                prog.text.append((a + 4 * k, NOP, st.line + "  (padding)"))
            return
        elif m in (".org", ".align") and st.section == "data":
            return  # a gap: data memory starts zeroed, nothing to write
        else:
            raw = bytes(st.size)
        if st.section == "data":
            for k, b in enumerate(raw):
                prog.data[a + k] = b
        elif raw:
            if a % 4 or len(raw) % 4:
                raise AsmError("data in .text must be whole aligned words "
                               "(use .word, or put it in .data)")
            for k in range(0, len(raw), 4):
                prog.text.append((a + k, int.from_bytes(raw[k:k + 4], "little"),
                                  st.line if k == 0 else "  (cont.)"))

    def reg(self, text):
        r = REGS.get(text.strip().lower())
        if r is None:
            raise AsmError("expected a register, got %r" % text)
        return r

    def mem(self, text, st):
        """'off(reg)' or '(reg)' -> (offset, reg)."""
        m = re.fullmatch(r"(.*)\(\s*([A-Za-z0-9]+)\s*\)", text.strip())
        if not m:
            raise AsmError("expected offset(register), got %r" % text)
        off = self.value(m.group(1), st) if m.group(1).strip() else 0
        return off, self.reg(m.group(2))

    def rel(self, text, st):
        """pc-relative offset from this instruction to a target address."""
        return self.value(text, st) - st.addr

    def nops(self, st, n):
        if len(st.ops) != n:
            raise AsmError("%s takes %d operand%s" % (st.mnem, n, "s"[:n != 1]))

    def encode(self, st):
        m, ops = st.mnem, st.ops
        if m in R_TYPE:
            self.nops(st, 3)
            f3, f7 = R_TYPE[m]
            return [enc_r(f7, self.reg(ops[2]), self.reg(ops[1]), f3,
                          self.reg(ops[0]), OP_REG)]
        if m in I_ALU:
            self.nops(st, 3)
            return [enc_i(self.value(ops[2], st), self.reg(ops[1]), I_ALU[m],
                          self.reg(ops[0]), OP_IMM)]
        if m in I_SHIFT:
            self.nops(st, 3)
            f3, f7 = I_SHIFT[m]
            sh = self.value(ops[2], st)
            if not 0 <= sh < 32:
                raise AsmError("shift amount %d out of range 0..31" % sh)
            return [enc_r(f7, sh, self.reg(ops[1]), f3, self.reg(ops[0]), OP_IMM)]
        if m in LOADS:
            self.nops(st, 2)
            off, base = self.mem(ops[1], st)
            return [enc_i(off, base, LOADS[m], self.reg(ops[0]), OP_LOAD)]
        if m in STORES:
            self.nops(st, 2)
            off, base = self.mem(ops[1], st)
            return [enc_s(off, self.reg(ops[0]), base, STORES[m])]
        if m in BRANCHES:
            self.nops(st, 3)
            return [enc_b(self.rel(ops[2], st), self.reg(ops[1]),
                          self.reg(ops[0]), BRANCHES[m])]
        if m in BRANCH_SWAP:
            self.nops(st, 3)
            real, _ = BRANCH_SWAP[m]
            return [enc_b(self.rel(ops[2], st), self.reg(ops[0]),
                          self.reg(ops[1]), BRANCHES[real])]
        if m in BRANCH_ZERO:
            self.nops(st, 2)
            real, zero_first = BRANCH_ZERO[m]
            r = self.reg(ops[0])
            rs1, rs2 = (0, r) if zero_first else (r, 0)
            return [enc_b(self.rel(ops[1], st), rs2, rs1, BRANCHES[real])]
        if m in ("lui", "auipc"):
            self.nops(st, 2)
            return [enc_u(self.value(ops[1], st), self.reg(ops[0]),
                          OP_LUI if m == "lui" else OP_AUIPC)]
        if m == "jal":
            if len(ops) == 1:
                return [enc_j(self.rel(ops[0], st), 1)]
            self.nops(st, 2)
            return [enc_j(self.rel(ops[1], st), self.reg(ops[0]))]
        if m == "jalr":
            if len(ops) == 1:
                return [enc_i(0, self.reg(ops[0]), 0, 1, OP_JALR)]
            if len(ops) == 2:
                off, base = self.mem(ops[1], st)
                return [enc_i(off, base, 0, self.reg(ops[0]), OP_JALR)]
            self.nops(st, 3)
            return [enc_i(self.value(ops[2], st), self.reg(ops[1]), 0,
                          self.reg(ops[0]), OP_JALR)]
        if m == "fence":
            if not ops:
                pred = succ = 0xF
            else:
                self.nops(st, 2)
                pred, succ = self.fence_set(ops[0]), self.fence_set(ops[1])
            return [(pred << 24) | (succ << 20) | OP_FENCE]
        if m in ("ecall", "ebreak"):
            self.nops(st, 0)
            return [OP_SYSTEM | ((m == "ebreak") << 20)]
        # pseudo-instructions
        if m == "nop":
            self.nops(st, 0)
            return [NOP]
        if m == "li":
            rd = self.reg(ops[0])
            seq = self.li_seq(self.value(ops[1], st))
            if st.size == 8 and len(seq) == 1:  # sized before value was known
                lui, addi = (seq[0][0], 0) if seq[0][0] is not None \
                    else (0, seq[0][1])
                seq = [(lui, None), (None, addi)]
            out, src = [], 0
            for lui, addi in seq:
                if lui is not None:
                    out.append(enc_u(lui, rd, OP_LUI))
                    src = rd
                else:
                    out.append(enc_i(addi, src, 0, rd, OP_IMM))
            return out
        if m == "la":
            self.nops(st, 2)
            rd, v = self.reg(ops[0]), self.value(ops[1], st)
            return [enc_u(hi20(v), rd, OP_LUI), enc_i(lo12(v), rd, 0, rd, OP_IMM)]
        if m in ("call", "tail"):
            self.nops(st, 1)
            link, tmp = (1, 1) if m == "call" else (0, 6)
            off = self.rel(ops[0], st)
            return [enc_u(hi20(off), tmp, OP_AUIPC),
                    enc_i(lo12(off), tmp, 0, link, OP_JALR)]
        two = {"mv": lambda d, s: enc_i(0, s, 0, d, OP_IMM),
               "not": lambda d, s: enc_i(-1, s, 4, d, OP_IMM),
               "neg": lambda d, s: enc_r(0x20, s, 0, 0, d, OP_REG),
               "seqz": lambda d, s: enc_i(1, s, 3, d, OP_IMM),
               "snez": lambda d, s: enc_r(0, s, 0, 3, d, OP_REG),
               "sltz": lambda d, s: enc_r(0, 0, s, 2, d, OP_REG),
               "sgtz": lambda d, s: enc_r(0, s, 0, 2, d, OP_REG)}
        if m in two:
            self.nops(st, 2)
            return [two[m](self.reg(ops[0]), self.reg(ops[1]))]
        if m == "j":
            self.nops(st, 1)
            return [enc_j(self.rel(ops[0], st), 0)]
        if m == "jr":
            self.nops(st, 1)
            return [enc_i(0, self.reg(ops[0]), 0, 0, OP_JALR)]
        if m == "ret":
            self.nops(st, 0)
            return [enc_i(0, 1, 0, 0, OP_JALR)]
        raise AsmError("unknown instruction %r" % m)

    @staticmethod
    def fence_set(text):
        bits = {"i": 8, "o": 4, "r": 2, "w": 1}
        t = text.strip().lower()
        if not t or any(c not in bits for c in t) or len(set(t)) != len(t):
            raise AsmError("bad fence set %r (use letters from iorw)" % text)
        return sum(bits[c] for c in t)


def assemble(source):
    """Assemble RV32I source text and return a Program."""
    asm = Assembler(source)
    asm.pass1()
    return asm.pass2()


def main(argv=None):
    ap = argparse.ArgumentParser(description="RV32I assembler for rv32i-core")
    ap.add_argument("source")
    ap.add_argument("-o", "--output", help="instruction image (default: "
                    "<source>.hex)")
    ap.add_argument("--dmem", help="data image (default: next to -o, .dmem)")
    args = ap.parse_args(argv)
    out = args.output or os.path.splitext(args.source)[0] + ".hex"
    dmem = args.dmem or os.path.splitext(out)[0] + ".dmem"
    with open(args.source, encoding="utf-8") as f:
        source = f.read()
    try:
        prog = assemble(source)
    except AsmError as e:
        print("%s: %s" % (args.source, e), file=sys.stderr)
        return 1
    name = os.path.basename(args.source)
    for path, text in ((out, prog.text_hex("assembled from %s by rvasm" % name)),
                       (dmem, prog.data_hex("data for %s (rvasm)" % name))):
        d = os.path.dirname(path)
        if d:
            os.makedirs(d, exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
