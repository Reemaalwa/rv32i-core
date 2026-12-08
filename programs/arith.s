# arith.s: every RV32I register-register and register-immediate ALU
# instruction on hand-picked operands (signed vs unsigned, shifts by more
# than 31, sign-extended immediates, overflow wrap, writes to x0).
# Expected results, worked out by hand, are in arith.expect.

        .text
        li    x1, 0x12345678        # positive
        li    x2, 0xF0F0F0F0        # negative as signed
        li    x3, 5
        li    x4, -3
        li    x5, 33                # shifts use only the low 5 bits -> 1

        # register-register
        add   x6,  x1, x2           # 0x03254768 (carry out dropped)
        sub   x7,  x1, x2           # 0x21436588
        and   x8,  x1, x2           # 0x10305070
        or    x9,  x1, x2           # 0xF2F4F6F8
        xor   x10, x1, x2           # 0xE2C4A688
        sll   x11, x1, x5           # 0x2468ACF0
        srl   x12, x2, x5           # 0x78787878
        sra   x13, x2, x5           # 0xF8787878
        slt   x14, x2, x1           # 1: negative < positive
        sltu  x15, x2, x1           # 0: 0xF0F0F0F0 > 0x12345678 unsigned
        slt   x16, x4, x3           # 1: -3 < 5
        sltu  x17, x4, x3           # 0: 0xFFFFFFFD > 5 unsigned

        # register-immediate
        addi  x18, x1, -1           # 0x12345677
        xori  x19, x1, -1           # 0xEDCBA987 (bitwise not)
        ori   x20, x3, 0x7F0        # 0x000007F5
        andi  x21, x2, -256         # 0xF0F0F000 (imm sign-extends)
        slti  x22, x4, -2           # 1: -3 < -2
        sltiu x23, x4, -2           # 1: 0xFFFFFFFD < 0xFFFFFFFE
        slti  x24, x3, 5            # 0: 5 < 5 is false
        slli  x25, x3, 31           # 0x80000000
        srli  x26, x2, 28           # 0x0000000F
        srai  x27, x2, 28           # 0xFFFFFFFF
        srai  x28, x1, 4            # 0x01234567

        # odds and ends
        li    x29, 0x7FFFFFFF
        addi  x29, x29, 1           # wraps to 0x80000000, no trap
        neg   x30, x3               # 0xFFFFFFFB
        addi  x0, x0, 5             # writes to x0 are discarded
        seqz  x31, x0               # 1: x0 is still zero
done:   ecall
