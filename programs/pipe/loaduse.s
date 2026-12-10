# loaduse.s: every kind of instruction that uses a loaded register right
# after the load (step 32). The hazard unit stalls the consumer for one
# cycle and the data is forwarded from WB: ALU rs1, rs2 and both, store
# data, store address, load address (pointer chasing), a sign-extended
# byte, a branch operand and a JALR base, plus a load into x0 (no stall)
# and a load-use in every iteration of a loop.
# Control hazards are still open until step 33, so every branch and jump
# keeps two NOPs after it.
# Expected final state, worked out by hand, is in loaduse.expect.

        .data
        .org  0x200
ptrs:   .word 0x204             # 0x200: points at the next word
        .word 0x208             # 0x204: points at the next word
        .word 41                # 0x208
        .word -5                # 0x20c
        .word 0x00000080        # 0x210: byte 0x80
        .word done              # 0x214: code address of `done`
out:    .space 16               # 0x218..0x227, written by the program
arr:    .word 3, 30, 300, 3000  # 0x228

        .text
        la    s0, ptrs          # 0x200
        lw    t0, 0(s0)         # 0x204
        lw    t1, 0(t0)         # pointer chase: 0x208
        lw    t2, 0(t1)         # pointer chase: 41
        addi  a0, t2, 1         # rs1: 42
        lw    t3, 12(s0)        # -5
        sub   a1, x0, t3        # rs2: 5
        lw    t4, 8(s0)         # 41
        add   a2, t4, t4        # both: 82
        lw    t5, 8(s0)         # 41
        sw    t5, 24(s0)        # store data: mem 0x218 = 41
        lw    t6, 0(s0)         # 0x204
        sw    a0, 0x20(t6)      # store address: mem 0x224 = 42
        lb    s2, 16(s0)        # 0x80 -> 0xffffff80
        srai  a3, s2, 4         # 0xfffffff8
        lw    x0, 8(s0)         # load into x0: discarded
        add   a4, x0, x0        # 0
        lw    s5, 12(s0)        # -5
        bltz  s5, neg           # branch operand: taken
        nop
        nop
        addi  a5, x0, 1         # skipped
neg:    lw    s6, 20(s0)        # address of done
        jalr  ra, 0(s6)         # JALR base
        nop
        nop
        addi  a6, x0, 1         # skipped
done:   la    s7, arr           # 0x228
        li    s8, 4
        li    a7, 0
loop:   lw    s9, 0(s7)
        add   a7, a7, s9        # load-use every iteration: 3333
        addi  s7, s7, 4
        addi  s8, s8, -1
        bnez  s8, loop
        nop
        nop
        sw    a7, 28(s0)        # mem 0x21c = 3333
        ecall
