// RV32I integer register file: 32 x 32-bit.
// Two asynchronous read ports, one synchronous write port.
// x0 always reads as zero; writes to it are ignored.
module regfile (
    input  logic        clk,
    input  logic        rst,     // synchronous, clears all registers
    input  logic [4:0]  rs1,
    input  logic [4:0]  rs2,
    output logic [31:0] rd1,
    output logic [31:0] rd2,
    input  logic        we,
    input  logic [4:0]  rd,
    input  logic [31:0] wd
);
    logic [31:0] regs [1:31];

    always_ff @(posedge clk) begin
        if (rst) begin
            for (int i = 1; i < 32; i++) regs[i] <= 32'd0;
        end else if (we && rd != 5'd0) begin
            regs[rd] <= wd;
        end
    end

    assign rd1 = (rs1 == 5'd0) ? 32'd0 : regs[rs1];
    assign rd2 = (rs2 == 5'd0) ? 32'd0 : regs[rs2];
endmodule
