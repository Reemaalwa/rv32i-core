# PROJECT: rv32i-core

- **Name:** rv32i-core
- **Category:** hardware
- **Status:** in-progress
- **Next project:**

A RISC-V RV32I processor written in SystemVerilog, built first as a
single-cycle core and then as a 5-stage pipeline with forwarding, hazard
detection and branch prediction. Everything is verified in simulation
(Icarus Verilog) with self-checking testbenches, a small Python assembler,
a Python golden-model instruction set simulator (ISS) and randomized
lockstep comparison. No FPGA or physical hardware is needed.

Toolchain: `iverilog`/`vvp` (SystemVerilog-2012 subset), GNU make, Python 3.
Run everything with `make test`.

## Plan

### Building blocks
- [x] 1. ALU: add/sub/and/or/xor + zero flag, self-checking testbench, Makefile `test` target
- [x] 2. ALU: shifts (sll/srl/sra) and set-less-than (slt/sltu) + tests
- [x] 3. Register file: 2 async read ports, 1 sync write port, x0 hardwired to zero + testbench
- [x] 4. Immediate generator for I/S/B/U/J formats + testbench
- [x] 5. Instruction decoder / main control unit for all RV32I opcodes + testbench
- [x] 6. Branch comparator (beq/bne/blt/bge/bltu/bgeu) + testbench
- [x] 7. Instruction memory with `$readmemh` program loading
- [x] 8. Data memory with byte/half/word stores and sign/zero-extended loads + testbench

### Single-cycle core
- [x] 9. Single-cycle datapath: R-type and I-type ALU instructions
- [x] 10. Datapath: loads and stores
- [x] 11. Datapath: conditional branches
- [x] 12. Datapath: JAL / JALR
- [x] 13. Datapath: LUI / AUIPC
- [x] 14. ECALL/EBREAK halt signal, FENCE treated as NOP
- [x] 15. Core-level testbench harness: load hex, run to halt, dump/check registers

### Software tooling
- [x] 16. Python assembler for RV32I (all base instructions, labels, common pseudo-ops)
- [x] 17. Assembler unit tests (encodings checked against the ISA spec)
- [x] 18. Program test: arithmetic and logic
- [x] 19. Program test: loads/stores of every width
- [x] 20. Program test: loops and branches (sum 1..N)
- [x] 21. Program test: function calls and stack with JAL/JALR
- [x] 22. Python golden-model ISS
- [x] 23. ISS unit tests
- [x] 24. RTL commit-trace output (pc, instruction, rd write) per retired instruction
- [ ] 25. Lockstep checker: compare RTL trace against ISS trace
- [ ] 26. Constrained-random instruction program generator
- [ ] 27. Random regression (many seeds) wired into `make test`
- [ ] 28. Memory-mapped `tohost` console output for printing from programs

### Pipelined core
- [ ] 29. 5-stage pipeline: IF/ID/EX/MEM/WB stage registers (no hazards handled)
- [ ] 30. Register-file write-before-read bypass
- [ ] 31. Forwarding unit (EX/MEM and MEM/WB -> EX) + unit test
- [ ] 32. Load-use hazard detection and stall
- [ ] 33. Control hazards: branch/jump resolution and pipeline flush
- [ ] 34. Run every program test on the pipelined core
- [ ] 35. Random lockstep regression on the pipelined core
- [ ] 36. Cycle and instret counters, CPI report
- [ ] 37. Static branch prediction (backward-taken / forward-not-taken)
- [ ] 38. Benchmarks: fibonacci, bubble sort, memcpy
- [ ] 39. CPI comparison report: single-cycle vs pipeline vs pipeline+prediction
- [ ] 40. Illegal-instruction and misaligned-access detection (trap/halt with cause)

### Quality and docs
- [ ] 41. Warning-clean build with `-Wall`
- [ ] 42. GitHub Actions CI running `make test`
- [ ] 43. `make wave` VCD dump targets and how-to
- [ ] 44. Datapath and pipeline diagrams with hazard explanations in docs/
- [ ] 45. Final README polish: overview, how to run, results, what was learned
