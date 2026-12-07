// Data memory: DEPTH x 32-bit words, little-endian, byte addressed.
//
//   Loads  (combinational):  funct3 = LB 000, LH 001, LW 010, LBU 100, LHU 101
//   Stores (on posedge clk): funct3 = SB 000, SH 001, SW 010
//
// The byte/halfword lane comes from addr[1:0] (halfwords use addr[1]).
// Accesses are assumed naturally aligned: a misaligned halfword/word just
// uses the containing aligned lane. Misaligned-access detection is a
// separate, later step.
//
// Addresses past the end of the memory read as 0 and ignore writes, so they
// can later be claimed for memory-mapped I/O without aliasing into RAM.
module dmem #(
    parameter int DEPTH = 4096              // words (16 KiB)
) (
    input  logic        clk,
    input  logic        we,
    input  logic [2:0]  funct3,
    input  logic [31:0] addr,
    input  logic [31:0] wdata,
    output logic [31:0] rdata
);
    localparam int AW = $clog2(DEPTH);

    logic [31:0] mem [0:DEPTH-1];
    initial for (int i = 0; i < DEPTH; i++) mem[i] = 32'd0;

    logic [29:0]   word;
    logic          in_range;
    logic [AW-1:0] idx;
    logic [1:0]    off;
    assign word     = addr[31:2];
    assign in_range = (word < DEPTH);
    assign idx      = word[AW-1:0];
    assign off      = addr[1:0];

    // ---- loads -----------------------------------------------------------
    // (Plain assigns rather than always_comb: Icarus does not support
    // constant part-selects inside always_* blocks.)
    logic [31:0] rword;
    logic [7:0]  rbyte;
    logic [15:0] rhalf;
    logic [31:0] lb, lh, lbu, lhu;
    assign rword = in_range ? mem[idx] : 32'd0;
    assign rbyte = rword >> (8 * off);
    assign rhalf = off[1] ? rword[31:16] : rword[15:0];
    assign lb    = {{24{rbyte[7]}}, rbyte};
    assign lh    = {{16{rhalf[15]}}, rhalf};
    assign lbu   = {24'd0, rbyte};
    assign lhu   = {16'd0, rhalf};

    always_comb begin
        case (funct3)
            3'b000:  rdata = lb;
            3'b001:  rdata = lh;
            3'b100:  rdata = lbu;
            3'b101:  rdata = lhu;
            default: rdata = rword;                      // lw
        endcase
    end

    // ---- stores: merge the new bytes into the old word -------------------
    // The store value is replicated into every lane; byte enables pick which
    // lanes replace the old word's bytes.
    logic [3:0]  be;
    logic [31:0] wrep, mask, merged;
    assign be   = (funct3[1:0] == 2'b00) ? (4'b0001 << off) :
                  (funct3[1:0] == 2'b01) ? (off[1] ? 4'b1100 : 4'b0011) :
                                           4'b1111;
    assign wrep = (funct3[1:0] == 2'b00) ? {4{wdata[7:0]}} :
                  (funct3[1:0] == 2'b01) ? {2{wdata[15:0]}} : wdata;
    assign mask   = {{8{be[3]}}, {8{be[2]}}, {8{be[1]}}, {8{be[0]}}};
    assign merged = (wrep & mask) | (rword & ~mask);

    always_ff @(posedge clk)
        if (we && in_range) mem[idx] <= merged;
endmodule
