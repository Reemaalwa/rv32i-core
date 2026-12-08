# calls.s: function calls and a stack, following the standard RISC-V
# calling convention (arguments and results in a0/a1, ra = return address,
# s0-s11 callee-saved, sp 16-byte aligned and growing down).
#
#   fact(10)   recursive, calls the leaf mul() for each multiply
#   fib(15)    doubly recursive (1973 calls, 14 stack frames deep)
#   square()   ends in a tail call to mul()
#   clobber()  saves s1/s2 on the stack, trashes them, restores them
#
# The final state checks the results, that sp and every callee-saved
# register come back unchanged, and what the deepest fib frame left on the
# stack. Expected values, worked out by hand, are in calls.expect.

        .equ  STACK_TOP, 0x4000     # end of the 16 KiB data memory

        .data
        .org  0x200
results: .space 16

        .text
_start: li    sp, STACK_TOP
        li    s1, 0x5A5A5A5A        # canaries: callees must preserve these
        li    s2, 0x0F1E2D3C
        la    s3, results

        li    a0, 10
        call  fact
        sw    a0, 0(s3)
        mv    s4, a0

        li    a0, 15
        call  fib
        sw    a0, 4(s3)
        mv    s5, a0

        li    a0, 1000
        call  square
        sw    a0, 8(s3)
        mv    s6, a0

        li    a0, 7
        call  clobber
        sw    a0, 12(s3)
        mv    s7, a0
        mv    s8, sp                # must be STACK_TOP again
        ebreak

# fact(n) = n < 2 ? 1 : n * fact(n - 1)
fact:   li    t0, 2
        blt   a0, t0, fact_base
        addi  sp, sp, -16
        sw    ra, 12(sp)
        sw    s0, 8(sp)
        mv    s0, a0                # keep n across the call
        addi  a0, a0, -1
        call  fact
        mv    a1, s0
        call  mul                   # a0 = fact(n - 1) * n
        lw    ra, 12(sp)
        lw    s0, 8(sp)
        addi  sp, sp, 16
        ret
fact_base:
        li    a0, 1
        ret

# fib(n) = n < 2 ? n : fib(n - 1) + fib(n - 2)
fib:    li    t0, 2
        blt   a0, t0, fib_base
        addi  sp, sp, -16
        sw    ra, 12(sp)
        sw    s0, 8(sp)
        sw    s1, 4(sp)
        mv    s0, a0                # n
        addi  a0, s0, -1
        call  fib                   # returns to 0xe4
        mv    s1, a0                # fib(n - 1)
        addi  a0, s0, -2
        call  fib
        add   a0, a0, s1
        lw    ra, 12(sp)
        lw    s0, 8(sp)
        lw    s1, 4(sp)
        addi  sp, sp, 16
        ret
fib_base:
        ret                         # fib(0) = 0, fib(1) = 1

# square(x) = x * x, as a tail call: mul returns straight to our caller
square: mv    a1, a0
        tail  mul

# clobber(x) = ~(x + 3), using s1 and s2 as scratch
clobber:
        addi  sp, sp, -8
        sw    s1, 4(sp)
        sw    s2, 0(sp)
        li    s1, -1
        li    s2, 3
        add   a0, a0, s2
        xor   a0, a0, s1
        lw    s2, 0(sp)
        lw    s1, 4(sp)
        addi  sp, sp, 8
        ret

# mul(a, b) = a * b (low 32 bits), shift-and-add. Leaf: no stack frame.
mul:    li    t0, 0
mul_loop:
        andi  t1, a1, 1
        beqz  t1, mul_skip
        add   t0, t0, a0
mul_skip:
        slli  a0, a0, 1
        srli  a1, a1, 1
        bnez  a1, mul_loop
        mv    a0, t0
        ret
