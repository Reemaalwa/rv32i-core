// 32-bit combinational ALU for RV32I.
`include "rv32i_defs.svh"

module alu (
    input  logic [3:0]  op,
    input  logic [31:0] a,
    input  logic [31:0] b,
    output logic [31:0] y,
    output logic        zero
);
    always_comb begin
        case (op)
            `ALU_ADD: y = a + b;
            `ALU_SUB: y = a - b;
            `ALU_AND: y = a & b;
            `ALU_OR:  y = a | b;
            `ALU_XOR: y = a ^ b;
            default:  y = 32'd0;
        endcase
    end

    assign zero = (y == 32'd0);
endmodule
