# sum.s: x2 = 10 + 9 + ... + 1, stored to and reloaded from 0x1000,
# then ECALL. (Same program as the hand-encoded tools/tests/golden/sum.hex.)

        .text
        addi  x1, x0, 10        # n
        addi  x2, x0, 0         # sum
loop:   add   x2, x2, x1
        addi  x1, x1, -1
        bne   x1, x0, loop
        lui   x3, 0x1           # x3 = 0x1000
        sw    x2, 0(x3)
        fence
        lw    x4, 0(x3)
        auipc x5, 0             # x5 = address of this instruction (0x24)
        ecall                   # halt
        addi  x6, x0, 1         # never executed
