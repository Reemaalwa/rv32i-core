# hello.s: print text and numbers through the memory-mapped console.
#
# A store to CONSOLE (0x10000000) sends its low byte to the console
# (tb_core_run prints it and +console= saves it; the ISS does the same).
# RV32I has no divide, so print_dec converts to decimal by subtracting
# powers of ten from a table. Expected output: programs/hello.console.

    .equ CONSOLE, 0x10000000

    .data
greeting: .asciz "Hello from rv32i-core!\n"
sum_msg:  .asciz "sum 1..100 = "
hex_msg:  .asciz "\nmagic = 0x"
neg_msg:  .asciz "\n-12345 = "
min_msg:  .asciz "\nINT_MIN = "
zero_msg: .asciz "\nzero = "
bye_msg:  .asciz "\nbye\n"
    .align 2
pow10:    .word 1000000000, 100000000, 10000000, 1000000, 100000
          .word 10000, 1000, 100, 10, 1, 0

    .text
    li    sp, 0x4000            # top of the 16 KiB data memory
    li    s0, CONSOLE

    la    a0, greeting
    call  puts

    la    a0, sum_msg
    call  puts
    li    a0, 0                 # 1 + 2 + ... + 100
    li    t0, 100
sum_loop:
    add   a0, a0, t0
    addi  t0, t0, -1
    bnez  t0, sum_loop
    mv    s1, a0                # checked in hello.expect
    call  print_dec

    la    a0, hex_msg
    call  puts
    li    a0, 0xdeadbeef
    call  print_hex

    la    a0, neg_msg
    call  puts
    li    a0, -12345
    call  print_dec

    la    a0, min_msg
    call  puts
    li    a0, 0x80000000        # negating it overflows back to itself
    call  print_dec

    la    a0, zero_msg
    call  puts
    li    a0, 0
    call  print_dec

    la    a0, bye_msg
    call  puts
    ecall

# puts(a0 = address of a NUL-terminated string)
puts:
    lbu   t0, 0(a0)
    beqz  t0, puts_done
    sb    t0, 0(s0)
    addi  a0, a0, 1
    j     puts
puts_done:
    ret

# print_hex(a0): eight lower-case hex digits
print_hex:
    li    t1, 28
    li    t2, 10
hex_loop:
    srl   t0, a0, t1
    andi  t0, t0, 15
    blt   t0, t2, hex_digit
    addi  t0, t0, 'a' - '0' - 10
hex_digit:
    addi  t0, t0, '0'
    sb    t0, 0(s0)
    addi  t1, t1, -4
    bgez  t1, hex_loop
    ret

# print_dec(a0): signed decimal, no leading zeros
print_dec:
    bgez  a0, dec_pos
    li    t0, '-'
    sb    t0, 0(s0)
    neg   a0, a0                # INT_MIN stays 0x80000000: fine as unsigned
dec_pos:
    la    t1, pow10
    li    t3, 0                 # nonzero once a digit has been printed
    li    t4, 1
dec_next:
    lw    t2, 0(t1)
    beqz  t2, dec_done          # the table ends with 0
    li    t0, 0
dec_sub:                        # t0 = a0 / t2, a0 = a0 % t2 (unsigned)
    bltu  a0, t2, dec_digit
    sub   a0, a0, t2
    addi  t0, t0, 1
    j     dec_sub
dec_digit:
    or    t3, t3, t0
    bnez  t3, dec_emit
    bne   t2, t4, dec_skip      # skip leading zeros, but always print 1s
dec_emit:
    addi  t0, t0, '0'
    sb    t0, 0(s0)
dec_skip:
    addi  t1, t1, 4
    j     dec_next
dec_done:
    ret
