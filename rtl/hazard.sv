// Load-use hazard detection for the 5-stage pipeline.
//
// A load's data comes back from data memory late in its MEM cycle, so it
// can only be forwarded to EX from the WB stage. If the instruction right
// behind a load (now in ID) reads the loaded register, it would reach EX
// one cycle too early. `load_use` asks the core to stall for one cycle:
//   - the PC and the IF/ID register hold (the dependent instruction stays
//     in ID and the next one stays in IF),
//   - a bubble goes into ID/EX in its place.
// One cycle later the load is in WB and the WB -> EX forward supplies the
// data.
//
// Only real source operands count, so instructions that do not read rs1
// or rs2 (LUI, AUIPC, JAL, FENCE, ECALL/EBREAK, the rs2 field of I-type
// instructions) never stall on a field that just happens to match:
//   rs1: JALR, branches, loads, stores, OP-IMM, OP
//   rs2: branches, stores, OP
// A load into x0 never stalls (x0 always reads zero), nor do bubbles.
`include "rv32i_defs.svh"

module hazard (
    input  logic        id_valid,
    input  logic [31:0] id_instr,
    input  logic        ex_valid,
    input  logic        ex_mem_read,
    input  logic [4:0]  ex_rd,
    output logic        load_use
);
    logic [6:0] opcode;
    logic [4:0] rs1, rs2;
    logic       uses_rs1, uses_rs2;
    assign opcode = id_instr[6:0];
    assign rs1    = id_instr[19:15];
    assign rs2    = id_instr[24:20];

    always_comb begin
        case (opcode)
            `OPC_JALR, `OPC_LOAD, `OPC_OP_IMM: begin
                uses_rs1 = 1'b1; uses_rs2 = 1'b0;
            end
            `OPC_BRANCH, `OPC_STORE, `OPC_OP: begin
                uses_rs1 = 1'b1; uses_rs2 = 1'b1;
            end
            default: begin
                uses_rs1 = 1'b0; uses_rs2 = 1'b0;
            end
        endcase
    end

    assign load_use = id_valid && ex_valid &&ex_mem_read && ex_rd != 5'd0 &&
                      ((uses_rs1 && rs1 == ex_rd) || (uses_rs2 && rs2 == ex_rd));
endmodule
