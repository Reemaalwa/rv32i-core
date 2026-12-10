# rv32i-core

A RISC-V RV32I CPU in SystemVerilog, verified entirely in simulation.

## Goals

- Implement the full RV32I base integer instruction set (minus CSRs).
- Build a **single-cycle** core first, then a **5-stage pipelined** core with
  forwarding, load-use stalls, branch flushes and static branch prediction.
- Verify every block with self-checking testbenches, and the whole core with:
  - a small Python **assembler** for writing test programs,
  - a Python **golden-model ISS** (instruction set simulator),
  - **randomized lockstep** comparison of RTL against the ISS.
- Measure and compare CPI across the core variants on small benchmarks.
- Needs no FPGA: Icarus Verilog, GNU make and Python 3 are enough.

## Layout

```
rtl/   synthesizable SystemVerilog
tb/    self-checking testbenches
tb/data/  memory images used by the testbenches
programs/ assembly test programs (.s) and their expected final
          states (.expect) and console output (.console), run by
          `make test`
tools/rvasm.py  RV32I assembler (Python 3, no dependencies)
tools/rviss.py  golden-model instruction set simulator
tools/lockstep.py  RTL-vs-ISS commit-trace comparison
tools/rvgen.py  constrained-random test-program generator
tools/regress.py  random RTL-vs-ISS regression over many seeds
build/ simulation outputs and assembled programs (ignored by git)
```

## Running the tests

```
make test
```

Requires `iverilog` / `vvp` (Icarus Verilog 11+) and GNU make.

The core testbench generates random programs from a fixed default seed.
To try another one:

```
make build/tb_core_sc.vvp
vvp -n build/tb_core_sc.vvp +seed=1234
```

### Assembling programs

`tools/rvasm.py` is a two-pass assembler for all 40 RV32I instructions,
with labels, `.equ` constants, expressions (`%hi`/`%lo`, `.`), data
directives (`.word/.half/.byte/.space/.ascii/.asciz/.align/.org`) and the
common pseudo-instructions (`li la mv not neg seqz snez sltz sgtz j jr ret
call tail nop beqz bnez blez bgez bltz bgtz bgt ble bgtu bleu`).

```
python3 tools/rvasm.py programs/sum.s -o build/sum.hex --dmem build/sum.dmem
```

The core has separate instruction and data memories, both starting at
address 0, so `.text` goes to the `.hex` image and `.data` to the `.dmem`
image. See the docstring at the top of `tools/rvasm.py` for the full syntax.
Its unit tests (`tools/tests/`) run first in `make test`, or alone with
`make test_asm`.

### Running a program on the core

`tb/tb_core_run.sv` loads a program image, runs the single-cycle core until
it executes ECALL or EBREAK, prints the registers and optionally checks or
dumps the final state. `make run` accepts an assembly source (assembled
first) or a ready-made `.hex` image:

```
make run PROG=programs/sum.s
make run PROG=programs/array_sum.s EXPECT=programs/array_sum.expect
make run PROG=my.hex DMEM=my.dmem DUMP=build/my.state  # write pc + x1..x31
make run PROG=programs/calls.s TRACE=build/calls.trace  # commit trace
```

`TRACE=` (plusarg `+trace=`) writes the RTL's commit trace: one line per
executed instruction with its pc, encoding, register write-back and store,
in the same format as the ISS (below). `make test` checks the trace of
`programs/sum.s` line for line against `tb/data/sum.trace`.

Expectation files list only what should be checked, one item per line:

```
pc 00000028          # halted here
x2 00000037          # register value
mem 1000 00000037    # 32-bit word at a byte address
```

Every `programs/<name>.s` is assembled and checked against
`programs/<name>.expect` as part of `make test` (`make prog_<name>` runs
one). A run fails if the program does
not halt within `+max_cycles` (default 100000) or any expectation is wrong.

### Golden-model ISS

`tools/rviss.py` is an instruction set simulator written straight from the
ISA spec, independent of the RTL. It models the same system as the RTL
testbench (separate 16 KiB instruction and data memories at address 0,
ECALL/EBREAK halt, FENCE as a NOP) and reads either assembly or the same
`$readmemh` images the RTL loads:

```
make iss PROG=programs/calls.s EXPECT=programs/calls.expect
python3 tools/rviss.py build/prog/sum.hex --dmem build/prog/sum.dmem \
    --trace build/sum.trace --dump build/sum.state
```

`--trace` writes one line per executed instruction (the commit trace used
for lockstep comparison against the RTL):

```
<pc> <instr>[ x<rd> <value>][ s<b|h|w> <addr> <data>]
00000008 00110133 x2 0000000a
00000010 00a12023 sw 00000200 00000037
```

Its unit tests (`tools/tests/test_rviss.py`, `make test_iss`) check every
instruction against hand-worked spec values (wrap-around, shift amounts,
signed vs unsigned compares, sign/zero-extended loads, sub-word stores,
JALR bit 0), halting, illegal instructions, the trace format, and that
every `programs/*.s` meets its `.expect` file with the same instruction
count the RTL reports.

### Lockstep: RTL vs ISS

`tools/lockstep.py` runs a program on the ISS and compares its commits
with the RTL's trace instruction by instruction (pc, encoding, register
write-back, store, and where each stops). `make test` does this for every
program (`make lockstep_<name>` runs one). On a mismatch it shows the
first divergent instruction with context and names the field that differs;
for example, with SLTU deliberately broken into a signed compare:

```
FAIL lockstep build/prog/arith.hex: divergence at instruction 17:
       00000034 00515633 x12 78787878
       00000038 405156b3 x13 f8787878
       0000003c 00112733 x14 00000001
  rtl  00000040 001137b3 x15 00000001
  iss  00000040 001137b3 x15 00000000
  - register write: rtl x15 <- 00000001, iss x15 <- 00000000
```

### Console output

A store of any width to `0x10000000` sends its low byte to a console,
in both the RTL testbench and the ISS. The address is past the end of
data memory, so it changes no RAM and reads as 0. `programs/hello.s`
prints text and numbers with small `puts` / `print_hex` / `print_dec`
routines (decimal by subtracting powers of ten, since RV32I has no
divide):

```
$ make run PROG=programs/hello.s
console: Hello from rv32i-core!
console: sum 1..100 = 5050
console: magic = 0xdeadbeef
console: -12345 = -12345
console: INT_MIN = -2147483648
console: zero = 0
console: bye
tb_core_run: build/run.hex halted at pc=000000d0 after 1549 instructions
```

`CONSOLE=<file>` on `make run` / `make iss` saves the raw bytes. Any
program with a `programs/<name>.console` file has its output checked
byte for byte on both the RTL and the ISS (`make console_<name>`).

### Random programs

`tools/rvgen.py` writes a constrained-random assembly program from a seed
(same seed, same program). Each program uses every kind of RV32I
instruction with random registers, corner-biased immediates and data, but
is built to be safe: loads and stores go through one base register (x31)
into a 256-byte buffer with aligned offsets, branches and jumps only go
forwards except the back edge of short counted loops (counter x30), and
JALR targets come from an `auipc` just before (sometimes with an odd
offset, to check bit 0 is cleared). Every program ends in ECALL or EBREAK.

```
make gen SEED=42            # writes build/rand/seed42.s
make run PROG=build/rand/seed42.s
```

Its unit tests (`make test_gen`) run 12 seeds on the ISS and check that
each halts, executes no illegal instruction, keeps every access aligned
and inside the buffer, only writes the reserved registers where allowed,
takes and skips plenty of branches, and that together they cover all 40
RV32I instructions.

### Random regression

`tools/regress.py` ties it together: for each seed it generates a
program, assembles it, runs it on the RTL with a commit trace and checks
that trace against the ISS in lockstep. `make test` runs 50 seeds (about
7,000 instructions, a few seconds); ask for more with

```
make regress SEEDS=1000 START=5000 [BLOCKS=120]
```

Passing seeds leave no files behind. A failing seed keeps its `.s`,
`.hex`, `.dmem` and `.trace` in `build/rand/` and the report shows the
divergence and the commands that reproduce it. As a check that it finds
real bugs, SRA was broken for a shift amount of 31 only: the directed
programs did not notice, while the regression flagged seeds 32, 37 and 45
of the first 50:

```
FAIL seed 45: divergence at instruction 47:
       000000b4 00a649b3 x19 471bdf0c
  rtl  000000b8 4155dab3 x21 00000001
  iss  000000b8 4155dab3 x21 ffffffff
  - register write: rtl x21 <- 00000001, iss x21 <- ffffffff
reproduce with:
  python3 tools/rvgen.py --seed 45 --blocks 60 -o build/rand/seed45.s
  ...
```

The driver's own tests (`make test_regress`) swap the RTL for a fake
simulator that injects faults (a flipped result bit, a crash, a missing
trace), so failure reporting is tested too.

### Pipelined core

`rtl/core_pipe.sv` is a classic 5-stage IF/ID/EX/MEM/WB pipeline with
forwarding (MEM->EX, WB->EX), a register-file write-before-read bypass,
a one-cycle load-use stall (`rtl/hazard.sv`) and a two-instruction flush
when a branch or jump is taken in EX. It runs the same programs as the
single-cycle core with no changes. `tb_core_run` drives it when built
with `-DCORE_PIPE`; `make test` runs every program on it, checking the
final state and comparing its commit trace with the ISS:

```
make pp_calls      # programs/calls.s on core_pipe: expect + lockstep
make pipe_control  # programs/pipe/control.s on core_pipe, core_sc, ISS
```

| program  | instructions | core_sc cycles | core_pipe cycles |
|----------|-------------:|---------------:|-----------------:|
| arith    |           36 |             36 |               40 |
| loops    |        3,781 |          3,781 |            6,181 |
| calls    |       23,113 |         23,113 |           33,159 |
| hello    |        1,549 |          1,549 |            2,515 |

The pipeline takes more cycles because each taken branch costs two
and each load-use pair one; the payoff in real hardware is a shorter
clock period (one stage per cycle instead of the whole datapath), which
this simulation does not model. Cycle counters, branch prediction and
a proper CPI report are the next steps.

## Progress

See [PROJECT.md](PROJECT.md) for the full 45-step plan.

- [x] Building blocks (8/8): ALU (all 10 RV32I operations), register file,
      immediate generator (I/S/B/U/J), instruction decoder / control unit
      (all 40 RV32I instructions, illegal-instruction detection), branch
      comparator, instruction memory (`$readmemh` image or `+imem=` plusarg),
      little-endian data memory (byte/half/word stores, signed and unsigned
      loads)
- [x] Single-cycle core (7/7): runs every RV32I instruction (all R-type
      and I-type ALU instructions, every load and store width, all six
      conditional branches, JAL/JALR, LUI/AUIPC); ECALL/EBREAK halt the core
      (`halt` output, PC parked) and FENCE is a NOP. Checked cycle-by-cycle
      (halt, PC + all registers) and at the end (whole data memory) against
      a reference model on directed and random programs, plus a harness
      that runs program files to halt and checks their final state
- [x] Software tooling (13/13): memory-mapped console at `0x10000000`
      (RTL testbench and ISS, `hello.s` output checked byte for byte);
      random lockstep regression
      (`tools/regress.py`, 50 seeds in `make test`, 200 seeds and
      28,866 instructions clean, 7 unit tests with fault injection);
      constrained-random program generator
      (`tools/rvgen.py`, 10 unit tests, covers all 40 instructions);
      golden-model ISS (`tools/rviss.py`) that
      runs assembly or hex images, writes a commit trace and checks
      expectation files (agrees with every program's `.expect` and with
      the RTL's instruction counts), with 30 unit tests; RTL commit trace
      (`+trace=`) in the same format, checked against a golden trace;
      lockstep checker (`tools/lockstep.py`, 11 unit tests) comparing
      RTL and ISS on every program, about 27,000 instructions in total;
      assembled program tests (`arith.s`:
      every ALU instruction, 32 hand-checked final values; `loadstore.s`:
      every load/store width, sign/zero extension, sub-word stores merged
      into words, negative offsets, 33 checks; `loops.s`: count-up,
      zero-trip, count-down, nested, shift-add multiply, popcount and
      signed-bound loops, 3781 instructions; `calls.s`: recursive
      factorial and fibonacci, a tail call and callee-saved registers on
      a real stack, 23113 instructions, 27 checks including the deepest
      stack frame's contents); RV32I assembler (all instructions, labels,
      expressions, data directives, pseudo-ops) with 28 unit tests: spec
      encodings for all 40 instructions, immediate round-trips through an
      independent decoder, pseudo-op expansions, `li` on 2000+ random
      values, error messages, and bit-exact agreement with the old
      hand-encoded programs. Test programs are now written in assembly
- [ ] Pipelined core (6/12): every program in `programs/` runs unchanged
      on the pipeline (`make pp_<name>`): its `.expect` file, a lockstep
      run of the pipeline's commit trace against the ISS (about 28,800
      instructions), `hello.s`'s console output and the golden `sum`
      trace; control hazards: branches and jumps resolve
      in EX and a redirect flushes the two wrong-path instructions behind
      them (predict not-taken: 2-cycle penalty when taken, none
      otherwise); `programs/pipe/control.s` puts register writes, stores
      and ECALLs in every wrong-path slot and checks none of them run,
      and the pipeline now retires exactly the ISS's instruction count;
      load-use hazard unit (`rtl/hazard.sv`)
      stalls an instruction that reads a just-loaded register for one
      cycle (only real rs1/rs2 readers, never x0; `tb_hazard` checks
      20,000 cases against a separate model), so a load can be used
      straight away (`programs/pipe/loaduse.s`: ALU operands, store data
      and address, pointer chasing, branch and JALR operands);
      forwarding unit (`rtl/forward.sv`, MEM->EX
      and WB->EX with MEM taking priority, never x0; `tb_forward` checks
      40,000 cases against a separate model) feeding the ALU, branch
      comparator and store data, so back-to-back dependent instructions
      just work (`programs/pipe/forward.s`); register-file
      write-before-read bypass (`regfile #(.BYPASS(1))`, checked against
      the plain register file in `tb_regfile`; `programs/pipe/bypass.s`
      loops forever without it); 5-stage IF/ID/EX/MEM/WB pipeline
      (`rtl/core_pipe.sv`) with valid bits per stage, branch/jump redirect
      from EX and a clean halt (fetch stops when ECALL/EBREAK is decoded,
      `halt` when it retires). `tb_core_run` drives either core
      (`-DCORE_PIPE`), tracing the WB stage on the pipeline. Each
      `programs/pipe/*.s` program reaches the same hand-checked state on
      the pipeline, `core_sc` and the ISS (`make pipe_<name>`)
- [ ] Quality and docs (0/5)
