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

## Progress

See [PROJECT.md](PROJECT.md) for the full 45-step plan.

- [x] Building blocks (8/8): ALU (all 10 RV32I operations), register file,
      immediate generator (I/S/B/U/J), instruction decoder / control unit
      (all 40 RV32I instructions, illegal-instruction detection), branch
      comparator, instruction memory (`$readmemh` image or `+imem=` plusarg),
      little-endian data memory (byte/half/word stores, signed and unsigned
      loads)
- [ ] Single-cycle core (6/7): datapath runs all R-type and I-type ALU
      instructions, every load and store width, all six conditional
      branches, JAL/JALR and LUI/AUIPC; ECALL/EBREAK halt the core
      (`halt` output, PC parked) and FENCE is a NOP; checked cycle-by-cycle
      (PC + all registers) and at the end (whole data memory) against a
      reference model on directed and random programs
- [ ] Software tooling (0/13)
- [ ] Pipelined core (0/12)
- [ ] Quality and docs (0/5)
