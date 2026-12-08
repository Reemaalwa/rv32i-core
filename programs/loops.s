# loops.s: loop shapes a compiler produces, each ending in a value that
# only comes out right if every branch goes the right way the right number
# of times. Expected results, worked out by hand, are in loops.expect.

        .equ  N, 100

        .text
# 1. count-up loop: a0 = 1 + 2 + ... + N
        li    a0, 0             # sum
        li    t0, 1             # i
        li    t1, N
up:     add   a0, a0, t0
        addi  t0, t0, 1
        ble   t0, t1, up        # while i <= N
        # a0 = 5050

# 2. zero-trip loop: for (i = 0; i < n; i++) with n = 0 never runs its body
        li    a1, 0
        li    t2, 0             # n
        li    t3, 0             # i
        j     zt_test
zt_body:
        addi  a1, a1, 1
        addi  t3, t3, 1
zt_test:
        blt   t3, t2, zt_body
        # a1 = 0

# 3. count-down loop: a2 = 1000 + 999 + ... + 1
        li    a2, 0
        li    t4, 1000
down:   add   a2, a2, t4
        addi  t4, t4, -1
        bgtz  t4, down
        # a2 = 500500

# 4. nested loops: for i in 1..10, for j in 1..i: a3 += 1, a4 += j
        li    a3, 0             # inner iterations = 55
        li    a4, 0             # sum of triangular numbers T1..T10 = 220
        li    s0, 1             # i
outer:  li    s1, 1             # j
inner:  addi  a3, a3, 1
        add   a4, a4, s1
        addi  s1, s1, 1
        bge   s0, s1, inner     # while j <= i
        addi  s0, s0, 1
        li    t5, 10
        bgeu  t5, s0, outer     # while i <= 10
        # s0 = 11, s1 = 11

# 5. shift-and-add multiply (RV32I has no mul): a5 = 1234 * 5678
        li    t0, 1234          # multiplicand, shifted left each round
        li    t1, 5678          # multiplier, shifted right each round
        li    a5, 0
mul:    andi  t2, t1, 1
        beqz  t2, mul_skip
        add   a5, a5, t0
mul_skip:
        slli  t0, t0, 1
        srli  t1, t1, 1
        bnez  t1, mul
        # a5 = 7006652, t0 = 1234 << 13 (5678 has 13 bits)

# 6. popcount by clearing the lowest set bit: a6 = bits set in 0xF0F0F00F
        li    t3, 0xF0F0F00F
        li    a6, 0
pop:    beqz  t3, pop_done
        addi  t4, t3, -1
        and   t3, t3, t4
        addi  a6, a6, 1
        j     pop
pop_done:
        # a6 = 16, t4 = 0x7FFFFFFF (from the last round, t3 = 0x80000000)

# 7. signed bound crossing zero: for (i = -5; i <= 5; i++). An unsigned
#    compare would see -4 as huge and stop after one iteration.
        li    t5, -5            # i
        li    t6, 5
        li    a7, 0             # iterations = 11
        li    s2, 0             # sum = 0
sgn:    add   s2, s2, t5
        addi  a7, a7, 1
        addi  t5, t5, 1
        bge   t6, t5, sgn       # while i <= 5 (signed)

        ecall
