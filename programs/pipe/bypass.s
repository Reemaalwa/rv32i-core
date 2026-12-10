# bypass.s: dependent instructions exactly 3 apart (2 instructions or NOPs
# in between), the closest spacing that is correct with the register
# file's write-before-read bypass (step 30) but no forwarding. The reader
# is in ID in the same cycle the writer is in WB, so without the bypass it
# would read the stale value. Branches and jumps have two NOPs after them
# (written before the flush in step 33). Expected final state is in
# bypass.expect.

        .text
        addi  x1, x0, 10            # n
        addi  x2, x0, 0             # sum
        addi  x3, x0, 0x200         # data pointer
        nop
loop:   add   x2, x2, x1            # sum += n
        addi  x1, x1, -1            # n -= 1
        nop
        nop
        bne   x1, x0, loop          # x1 from 3 slots earlier
        nop
        nop
        addi  x7, x0, 3
        addi  x8, x0, -1
        sw    x2, 0(x3)             # mem[0x200] = 55
        lw    x4, 0(x3)             # 55
        sll   x9, x8, x7            # x7 and x8 from 3 slots earlier: -8
        sub   x11, x0, x7           # -3
        addi  x5, x4, 1             # load value from 3 slots earlier: 56
        sra   x10, x9, x7           # -1
        nop
        slli  x6, x5, 4             # 0x380
        sb    x5, 4(x3)             # store data from 3 slots earlier
        nop
        lbu   x12, 4(x3)            # 0x38
        add   x13, x6, x11          # 0x380 - 3 = 0x37d
        jal   x14, f                # x14 = address of the NOP after it
        nop
        nop
        addi  x15, x0, 1            # skipped
f:      jalr  x16, 28(x14)          # 3rd instruction run after the jal; to `done`
        nop
        nop
        addi  x15, x0, 2            # skipped
done:   ecall
