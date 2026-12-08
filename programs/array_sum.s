# array_sum.s: add the 4 words of `array`, store the total just past the
# array, then EBREAK. (Same program as tools/tests/golden/array_sum.hex,
# with the data image now generated from the .data section.)

        .equ  COUNT, 4

        .data
        .org  0x100
array:  .word 0x1, 0x10, 0x100, -16
total:  .word 0                 # written by the program

        .text
        addi  x1, x0, array     # pointer (array is at 0x100)
        addi  x2, x0, COUNT     # count
        addi  x3, x0, 0         # total
loop:   lw    x4, 0(x1)
        add   x3, x3, x4
        addi  x1, x1, 4
        addi  x2, x2, -1
        bne   x2, x0, loop
        sw    x3, 0(x1)         # x1 now points at `total`
        ebreak                  # halt
