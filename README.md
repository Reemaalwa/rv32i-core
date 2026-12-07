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
programs/ program images (.hex), optional data images (.dmem) and
          expected final states (.expect) run by `make test`
build/ simulation outputs (ignored by git)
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

### Running a program on the core

`tb/tb_core_run.sv` loads a program image, runs the single-cycle core until
it executes ECALL or EBREAK, prints the registers and optionally checks or
dumps the final state:

```
make run PROG=programs/sum.hex
make run PROG=programs/array_sum.hex DMEM=programs/array_sum.dmem \
         EXPECT=programs/array_sum.expect
make run PROG=my.hex DUMP=build/my.state    # write pc + x1..x31
```

Expectation files list only what should be checked, one item per line:

```
pc 00000028          # halted here
x2 00000037          # register value
mem 1000 00000037    # 32-bit word at a byte address
```

Every `programs/<name>.hex` with a matching `.expect` file runs as part of
`make test` (`make prog_<name>` runs one). A run fails if the program does
not halt within `+max_cycles` (default 100000) or any expectation is wrong.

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
- [ ] Software tooling (0/13)
- [ ] Pipelined core (0/12)
- [ ] Quality and docs (0/5)
