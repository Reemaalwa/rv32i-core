// RV32I integer register file: 32 x 32-bit.
// Two asynchronous read ports, one synchronous write port.
// x0 always reads as zero; writes to it are ignored.
//
// BYPASS = 1 adds write-before-read: a read of the register being written
// this cycle returns the new value (wd) instead of the old one. In the
// pipeline this lets an instruction in ID read a value that the WB stage
// writes in the same cycle, as if the write happened in the first half of
// the clock and the read in the second. It must stay 0 in the single-cycle
// core, where wd depends combinationally on rd1/rd2 and a bypass would form
// a combinational loop.
module regfile #(
    parameter bit BYPASS = 1'b0
) (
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

    logic bp1, bp2;
    assign bp1 = BYPASS && we && rd == rs1;
    assign bp2 = BYPASS && we && rd == rs2;

    assign rd1 = (rs1 == 5'd0) ? 32'd0 : bp1 ? wd : regs[rs1];
    assign rd2 = (rs2 == 5'd0) ? 32'd0 : bp2 ? wd : regs[rs2];
endmodule
