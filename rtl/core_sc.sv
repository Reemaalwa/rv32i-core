// Single-cycle RV32I core.
//
// Every instruction is fetched, decoded, executed and written back in one
// clock cycle. Both memories are outside the core so testbenches and SoC
// wrappers choose what to put behind them:
//   - instruction memory is read combinationally (imem_addr / imem_rdata);
//   - data memory gets the ALU result as the address, rs2 as store data,
//     funct3 as the access width/signedness, a write enable and a read
//     strobe (for future MMIO), and returns already-extended load data
//     combinationally. Stores take effect on the clock edge.
//
//                 +--------+   rs1/rs2   +---------+  a  +-----+
//   pc --imem-->  | decode | ----------> | regfile | --> |     |
//    |            +--------+             +---------+     | ALU | --> write-back
//    |               | imm_sel              rd2  b_sel   |     |
//    |            +--------+  imm  ------------->[mux]-->|     |
//    +---------   | immgen | ------------------/         +-----+
//                 +--------+
//
// Implemented so far: R-type (OP) and I-type (OP-IMM) ALU instructions,
// loads (lb/lh/lw/lbu/lhu), stores (sb/sh/sw), conditional branches
// (beq/bne/blt/bge/bltu/bgeu), jumps (jal/jalr) and the upper-immediate
// instructions. LUI and AUIPC need no extra hardware: the decoder selects
// ALU operand A = 0 (LUI) or pc (AUIPC) and operand B = the U-immediate, so
// the ALU's add produces the result.
//
// Halting: ECALL and EBREAK (no OS or debugger here) assert `halt` while
// they are the current instruction and hold the PC on them, so the core
// stays parked with no further register or memory writes and `halt` stays
// high until reset. Testbenches run a program until `halt` goes high.
// FENCE is a NOP: there is one hart and no caches to order.
// Illegal instructions still just advance the PC (traps come in step 40).
`include "rv32i_defs.svh"

module core_sc (
    input  logic        clk,
    input  logic        rst,          // synchronous; pc <- 0, regs <- 0
    output logic [31:0] imem_addr,
    input  logic [31:0] imem_rdata,
    output logic [31:0] dmem_addr,
    output logic [31:0] dmem_wdata,
    output logic [2:0]  dmem_funct3,
    output logic        dmem_we,
    output logic        dmem_re,
    input  logic [31:0] dmem_rdata,
    output logic        halt          // ECALL/EBREAK reached; pc is frozen
);
    // ---- fetch -------------------------------------------------------------
    logic [31:0] pc, pc_plus4, instr;
    assign imem_addr = pc;
    assign instr     = imem_rdata;
    assign pc_plus4  = pc + 32'd4;

    // ---- decode --------------------------------------------------------------
    logic [2:0] imm_sel;
    logic [3:0] alu_op;
    logic [1:0] a_sel, wb_sel;
    logic       b_sel, reg_write, mem_read, mem_write;
    logic       branch, jal, jalr, illegal;

    decoder dec (
        .instr(instr), .imm_sel(imm_sel), .alu_op(alu_op), .a_sel(a_sel),
        .b_sel(b_sel), .reg_write(reg_write), .mem_read(mem_read),
        .mem_write(mem_write), .wb_sel(wb_sel), .branch(branch), .jal(jal),
        .jalr(jalr), .halt(halt), .illegal(illegal)
    );

    logic [4:0] rs1, rs2, rd;
    assign rs1 = instr[19:15];
    assign rs2 = instr[24:20];
    assign rd  = instr[11:7];

    logic [31:0] imm;
    immgen ig (.instr(instr), .sel(imm_sel), .imm(imm));

    // ---- register file -------------------------------------------------------
    logic [31:0] rs1_val, rs2_val, wb_val;
    regfile rf (
        .clk(clk), .rst(rst), .rs1(rs1), .rs2(rs2), .rd1(rs1_val),
        .rd2(rs2_val), .we(reg_write), .rd(rd), .wd(wb_val)
    );

    // ---- execute -------------------------------------------------------------
    logic [31:0] alu_a, alu_b, alu_y;
    logic        alu_zero;
    assign alu_a = (a_sel == `A_PC)   ? pc    :
                   (a_sel == `A_ZERO) ? 32'd0 : rs1_val;
    assign alu_b = (b_sel == `B_IMM)  ? imm   : rs2_val;

    alu alu_i (.op(alu_op), .a(alu_a), .b(alu_b), .y(alu_y), .zero(alu_zero));

    // ---- memory ----------------------------------------------------------------
    assign dmem_addr   = alu_y;         // rs1 + imm
    assign dmem_wdata  = rs2_val;
    assign dmem_funct3 = instr[14:12];
    assign dmem_we     = mem_write;
    assign dmem_re     = mem_read;

    // ---- write-back ------------------------------------------------------------
    // JAL/JALR write the link address pc + 4.
    assign wb_val = (wb_sel == `WB_MEM) ? dmem_rdata :
                    (wb_sel == `WB_PC4) ? pc_plus4   : alu_y;

    // ---- next pc ---------------------------------------------------------------
    // The ALU computes every target:
    //   branch (taken)  pc + B-immediate
    //   JAL             pc + J-immediate
    //   JALR            (rs1 + I-immediate) with bit 0 cleared
    // The comparator evaluates the branch condition on rs1/rs2 in parallel.
    logic        br_taken;
    logic [31:0] pc_next;
    branch_cmp bc (.funct3(instr[14:12]), .a(rs1_val), .b(rs2_val),
                   .taken(br_taken));

    assign pc_next = halt                       ? pc                  :
                     jalr                       ? {alu_y[31:1], 1'b0} :
                     (jal || (branch && br_taken)) ? alu_y             :
                                                     pc_plus4;

    always_ff @(posedge clk) begin
        if (rst) pc <= 32'd0;
        else     pc <= pc_next;
    end
endmodule
