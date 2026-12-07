// Branch comparator: evaluates the RV32I branch condition selected by
// funct3 (instr[14:12]) on rs1/rs2. funct3 010/011 are not branches and
// give taken = 0 (the decoder flags them illegal anyway).
module branch_cmp (
    input  logic [2:0]  funct3,
    input  logic [31:0] a,
    input  logic [31:0] b,
    output logic        taken
);
    logic eq, lt, ltu;
    assign eq  = (a == b);
    assign lt  = ($signed(a) < $signed(b));
    assign ltu = (a < b);

    always_comb begin
        case (funct3)
            3'b000:  taken = eq;     // beq
            3'b001:  taken = ~eq;    // bne
            3'b100:  taken = lt;     // blt
            3'b101:  taken = ~lt;    // bge
            3'b110:  taken = ltu;    // bltu
            3'b111:  taken = ~ltu;   // bgeu
            default: taken = 1'b0;
        endcase
    end
endmodule
