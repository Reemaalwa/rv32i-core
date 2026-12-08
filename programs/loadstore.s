# loadstore.s: every load and store width through the assembled-program
# path: sign vs zero extension of bytes and halves, sub-word stores merged
# into existing words, stores that keep only the low bits of rs2, and
# negative offsets. Expected results, worked out by hand, are in
# loadstore.expect.
#
# Data memory is little-endian, so the word 0x8899AABB at 0x100 holds the
# bytes BB AA 99 88 at 0x100..0x103.

        .data
        .org  0x100
src:    .word 0x8899AABB        # 0x100: BB AA 99 88
        .word 0x7F80FF01        # 0x104: 01 FF 80 7F
dst:    .space 32               # 0x108..0x127, written by the program

        .text
        la    s0, src           # 0x100
        la    s1, dst           # 0x108

        # loads of every width, signed and unsigned
        lw    a0, 0(s0)         # 0x8899AABB
        lb    a1, 0(s0)         # BB -> 0xFFFFFFBB
        lbu   a2, 0(s0)         # BB -> 0x000000BB
        lb    a3, 1(s0)         # AA -> 0xFFFFFFAA
        lbu   a4, 3(s0)         # 88 -> 0x00000088
        lh    a5, 0(s0)         # AABB -> 0xFFFFAABB
        lhu   a6, 2(s0)         # 8899 -> 0x00008899
        lh    a7, 6(s0)         # 7F80 -> 0x00007F80 (positive half)
        lb    t0, 4(s0)         # 01 -> 0x00000001 (positive byte)
        lb    t1, 5(s0)         # FF -> 0xFFFFFFFF
        lbu   t2, 6(s0)         # 80 -> 0x00000080

        # word store
        sw    a0, 0(s1)         # 0x108 = 0x8899AABB

        # build a word one byte at a time
        li    t3, 0x11
        sb    t3, 4(s1)
        li    t3, 0x22
        sb    t3, 5(s1)
        li    t3, 0x33
        sb    t3, 6(s1)
        li    t3, 0x44
        sb    t3, 7(s1)         # 0x10C = 0x44332211

        # two halves make a word; sh keeps the low 16 bits of a5
        sh    a5, 8(s1)         # 0x110 low  half = AABB
        sh    a6, 10(s1)        # 0x110 high half = 8899 -> 0x8899AABB

        # sub-word stores into the middle of an existing word
        sw    a0, 12(s1)        # 0x114 = 0x8899AABB
        sb    zero, 13(s1)      #       -> 0x889900BB
        sh    t1, 14(s1)        #       -> 0xFFFF00BB

        # only the low bits of rs2 are stored
        li    t4, 0x12345678
        sb    t4, 19(s1)        # 0x118 = 0x78000000 (top byte)
        sh    t4, 20(s1)        # 0x11C = 0x00005678

        # read back through a pointer past the end, with negative offsets
        addi  s2, s1, 32        # 0x128
        lw    s3, -32(s2)       # 0x108 -> 0x8899AABB
        lhu   s4, -26(s2)       # 0x10E: 33 44 -> 0x00004433
        lb    s5, -21(s2)       # 0x113: 88 -> 0xFFFFFF88
        lw    s6, -12(s2)       # 0x11C -> 0x00005678
        lh    s7, -14(s2)       # 0x11A: 00 78 -> 0x00007800
        lb    s8, -10(s2)       # 0x11E: 00 -> 0 (untouched byte)

        ebreak
