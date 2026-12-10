// Forwarding (bypass network) select logic for the 5-stage pipeline.
//
// For each source operand of the instruction in EX, pick where its value
// comes from:
//   FWD_NONE  the value read from the register file in ID (carried in ID/EX)
//   FWD_MEM   the result of the instruction one ahead, now in MEM
//   FWD_WB    the result of the instruction two ahead, now in WB
// The MEM stage wins over WB because it holds the younger (more recent)
// write to the register. x0 is never forwarded: it always reads zero, even
// if an instruction "writes" it. Bubbles (valid = 0) and instructions that
// do not write a register never forward.
//
// A load in MEM does not have its data yet in this design's EX stage
// timing (the classic load-use hazard), so the core must stall a dependent
// instruction for one cycle; the hazard unit (step 32) guarantees that.
`include "rv32i_defs.svh"

module forward (
    input  logic [4:0] ex_rs1,
    input  logic [4:0] ex_rs2,
    input  logic       mem_valid,
    input  logic       mem_reg_write,
    input  logic [4:0] mem_rd,
    input  logic       wb_valid,
    input  logic       wb_reg_write,
    input  logic [4:0] wb_rd,
    output logic [1:0] fwd_a,      // select for rs1
    output logic [1:0] fwd_b       // select for rs2
);
    logic mem_w, wb_w;
    assign mem_w = mem_valid && mem_reg_write && mem_rd != 5'd0;
    assign wb_w  = wb_valid  && wb_reg_write  && wb_rd  != 5'd0;

    assign fwd_a = (mem_w && mem_rd == ex_rs1) ? `FWD_MEM :
                   (wb_w  && wb_rd  == ex_rs1) ? `FWD_WB  : `FWD_NONE;
    assign fwd_b = (mem_w && mem_rd == ex_rs2) ? `FWD_MEM :
                   (wb_w  && wb_rd  == ex_rs2) ? `FWD_WB  : `FWD_NONE;
endmodule
