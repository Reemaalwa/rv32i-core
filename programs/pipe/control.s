# control.s: branches and jumps with no NOPs after them (step 33). The
# two instructions after every taken branch or jump are on the wrong path
# and must be flushed, so each of those slots holds something that would
# show up in the final state if it ran: a register write, a store, or an
# ECALL that would halt the core early. Covers all six branch conditions
# taken and not taken, JAL, JALR (call and return), a branch to a branch,
# back-to-back taken branches, a branch on a just-loaded value (load-use
# stall followed by a flush) and a counted loop.
# Expected final state, worked out by hand, is in control.expect.

        .data
        .org  0x300
flag:   .word -1                # 0x300
spill:  .word 0                 # 0x304: must stay 0
out:    .word 0                 # 0x308: loop result

        .text
        la    s0, flag
        li    a0, 0             # count of correct-path steps
        li    t0, 5
        li    t1, -3

        # taken branches: each condition once
        beq   t0, t0, c1
        ecall                   # wrong path
        addi  a0, a0, 100       # wrong path
c1:     addi  a0, a0, 1
        bne   t0, t1, c2
        sw    t0, 4(s0)         # wrong path: would write spill
        addi  a0, a0, 100
c2:     addi  a0, a0, 1
        blt   t1, t0, c3        # -3 < 5
        ecall
        ecall
c3:     addi  a0, a0, 1
        bge   t0, t1, c4        # 5 >= -3
        addi  a0, a0, 100
        addi  a0, a0, 100
c4:     addi  a0, a0, 1
        bltu  t0, t1, c5        # 5 < 0xfffffffd
        addi  a0, a0, 100
        ecall
c5:     addi  a0, a0, 1
        bgeu  t1, t0, c6
        addi  a0, a0, 100
        addi  a0, a0, 100
c6:     addi  a0, a0, 1         # a0 = 6

        # not taken: the following instructions must all run
        li    a1, 0
        beq   t0, t1, bad
        addi  a1, a1, 1
        bge   t1, t0, bad
        addi  a1, a1, 1
        bltu  t1, t0, bad
        addi  a1, a1, 1         # a1 = 3

        # branch to a branch, and back-to-back taken branches
        beq   x0, x0, hop1
        addi  a0, a0, 100
        addi  a0, a0, 100
hop1:   bne   t0, x0, hop2
        addi  a0, a0, 100
hop2:   beq   x0, x0, hop3
        ecall
hop3:   addi  a0, a0, 1         # a0 = 7

        # JAL / JALR call and return
        jal   ra, func
        addi  a2, a2, 10        # runs after the return: a2 = 11
        j     j1
        addi  a0, a0, 100
        ecall
j1:
        # branch on a value just loaded: stall, then flush
        lw    t2, 0(s0)         # -1
        bltz  t2, l1
        addi  a0, a0, 100
        sw    t2, 4(s0)
l1:     addi  a0, a0, 1         # a0 = 8

        # counted loop with a taken back edge each time
        li    t3, 10
        li    a3, 0
loop:   add   a3, a3, t3
        addi  t3, t3, -1
        bnez  t3, loop
        sw    a3, 8(s0)         # 55
        ecall

func:   addi  a2, x0, 1
        ret                     # jalr x0, 0(ra)
        addi  a2, a2, 100       # wrong path
        ecall                   # wrong path

bad:    li    a0, -1
        ecall
