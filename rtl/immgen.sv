// Immediate generator: extracts and sign-extends the immediate field of an
// RV32I instruction for the I, S, B, U and J formats (ISA spec, Fig. 2.4).
`include "rv32i_defs.svh"

module immgen (
    input  logic [31:0] instr,
    input  logic [2:0]  sel,
    output logic [31:0] imm
);
    logic [31:0] imm_i, imm_s, imm_b, imm_u, imm_j;

    // instr[31] is the sign bit in every format.
    assign imm_i = {{21{instr[31]}}, instr[30:20]};
    assign imm_s = {{21{instr[31]}}, instr[30:25], instr[11:7]};
    assign imm_b = {{20{instr[31]}}, instr[7], instr[30:25], instr[11:8], 1'b0};
    assign imm_u = {instr[31:12], 12'd0};
    assign imm_j = {{12{instr[31]}}, instr[19:12], instr[20], instr[30:21], 1'b0};

    always_comb begin
        case (sel)
            `IMM_I:  imm = imm_i;
            `IMM_S:  imm = imm_s;
            `IMM_B:  imm = imm_b;
            `IMM_U:  imm = imm_u;
            `IMM_J:  imm = imm_j;
            default: imm = 32'd0;
        endcase
    end
endmodule
