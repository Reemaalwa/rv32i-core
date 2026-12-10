# nohazard.s: a program that is correct on the pipelined core even before
# any hazard handling exists (step 29), and of course on core_sc and the ISS.
#
# Rules it follows:
#   - a register is read at least 4 instructions after it is written
#     (3 instructions or NOPs in between);
#   - the two instructions after every branch and jump are NOPs: the
#     unforwarded pipeline still executes them on a taken branch.
# Pseudo-ops that expand to two dependent instructions (la, large li) are
# avoided for the same reason. The instruction after each delay-slot pair
# writes x22; it must never run, so x22 stays 0.
# Expected final state (worked out by hand) is in nohazard.expect.

        .text
        addi  x1, x0, 5
        addi  x2, x0, -3
        lui   x3, 0x12345
        addi  x4, x0, 0x100         # data base
        nop
        add   x5, x1, x2            # 2
        sub   x6, x1, x2            # 8
        xor   x7, x1, x2            # 0xfffffff8
        addi  x8, x3, 0x678         # 0x12345678
        sltu  x9, x1, x2            # 1 (5 < 0xfffffffd unsigned)
        slt   x10, x1, x2           # 0
        srai  x15, x2, 1            # 0xfffffffe
        sw    x8, 0(x4)             # mem[0x100] = 0x12345678
        sb    x1, 5(x4)             # mem[0x104] = 0x00000500
        sh    x2, 10(x4)            # mem[0x108] = 0xfffd0000
        lw    x11, 0(x4)            # 0x12345678
        lb    x12, 0(x4)            # 0x00000078
        lhu   x13, 10(x4)           # 0x0000fffd
        lh    x14, 10(x4)           # 0xfffffffd
        nop
        add   x16, x11, x12         # 0x123456f0
here:   auipc x17, 0                # address of `here`
        jal   x18, j1               # x18 = address of the first NOP below
        nop
        nop
        addi  x22, x0, 1            # skipped
j1:     addi  x20, x0, 7
        addi  x21, x0, 7
        nop
        nop
        nop
        beq   x20, x21, b1          # taken
        nop
        nop
        addi  x22, x0, 2            # skipped
b1:     bne   x20, x21, bad         # not taken
        nop
        nop
        blt   x2, x1, b2            # taken: -3 < 5
        nop
        nop
        addi  x22, x0, 3            # skipped
b2:     bgeu  x2, x1, b3            # taken: 0xfffffffd >= 5 unsigned
        nop
        nop
        addi  x22, x0, 4            # skipped
b3:     auipc x24, 0                # address of b3
        nop
        nop
        nop
        jalr  x23, 32(x24)          # to `done` (b3 + 32)
        nop
        nop
        addi  x22, x0, 5            # skipped
done:   ecall
bad:    addi  x22, x0, 6
        ecall
