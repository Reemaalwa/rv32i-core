# forward.s: back-to-back dependencies resolved by the forwarding unit
# (step 31): MEM -> EX and WB -> EX for ALU operands, branch operands,
# store addresses and store data, MEM winning over WB for two writes to
# the same register, x0 never forwarded, and load data forwarded from WB.
# Written before steps 32-33, so it keeps one instruction between a load
# and its first use and two NOPs after every branch and jump; those are no
# longer needed (see loaduse.s and control.s) but the program still tests
# forwarding exactly as written.
# Expected final state, worked out by hand, is in forward.expect.

        .text
        addi  x1, x0, 1
        addi  x2, x1, 2             # 3      rs1 from MEM
        add   x3, x2, x1            # 4      rs1 from MEM, rs2 from WB
        sub   x4, x3, x2            # 1      rs1 from MEM, rs2 from WB
        addi  x5, x0, 7
        addi  x5, x0, 9             # newer write of x5
        add   x6, x5, x5            # 18     MEM (9) beats WB (7)
        addi  x0, x0, 5             # "writes" x0: must not be forwarded
        add   x7, x0, x1            # 1
        addi  x8, x0, 0x300         # data base
        sw    x6, 0(x8)             # address from MEM
        addi  x9, x0, -2
        sw    x9, 4(x8)             # store data from MEM
        lw    x10, 0(x8)            # 18
        addi  x11, x0, 1            # independent (load-use gap)
        add   x12, x10, x10         # 36     load data from WB
        lw    x13, 4(x8)            # -2
        nop
        sltu  x14, x13, x12         # 0      0xfffffffe < 36 is false
        lui   x15, 0x80000
        srai  x16, x15, 4           # 0xf8000000, rs1 from MEM
        addi  x17, x0, 5
        addi  x18, x0, 5
        bne   x17, x18, bad         # not taken: x18 from MEM, x17 from WB
        nop
        nop
        addi  x19, x0, 3
loop:   addi  x19, x19, -1
        bne   x19, x0, loop         # x19 from MEM, taken twice
        nop
        nop
        auipc x20, 0                # 0x7c
        jalr  x21, 20(x20)          # base from MEM, to `done` (0x90)
        nop
        nop
        addi  x22, x0, 1            # skipped
done:   ecall
bad:    addi  x22, x0, 2
        ecall
