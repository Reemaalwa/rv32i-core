// Main decoder / control unit for RV32I.
//
// Datapath contract:
//   - The ALU result is the write-back value for ALU ops, LUI (0 + imm) and
//     AUIPC (pc + imm), the address for loads/stores, and the target for
//     branches/JAL (pc + imm) and JALR (rs1 + imm, bit 0 cleared by the
//     datapath).
//   - Load/store width and signedness come straight from funct3
//     (instr[14:12]); branch condition likewise goes to the branch comparator.
//   - ECALL/EBREAK raise `halt`. FENCE decodes as a NOP.
//   - Anything not in RV32I (including CSR instructions and FENCE.I) raises
//     `illegal`, and an illegal instruction never writes registers or memory.
`include "rv32i_defs.svh"

module decoder (
    input  logic [31:0] instr,
    output logic [2:0]  imm_sel,
    output logic [3:0]  alu_op,
    output logic [1:0]  a_sel,
    output logic        b_sel,
    output logic        reg_write,
    output logic        mem_read,
    output logic        mem_write,
    output logic [1:0]  wb_sel,
    output logic        branch,
    output logic        jal,
    output logic        jalr,
    output logic        halt,
    output logic        illegal
);
    // Field extraction kept outside the always block (Icarus does not
    // support constant part-selects in always_* sensitivity).
    logic [6:0] opcode, funct7;
    logic [2:0] funct3;
    logic       alt;        // funct7 == 0100000 (SUB / SRA / SRAI)
    logic       f7_zero;
    logic       f7_ok;      // funct7 is 0000000 or 0100000
    assign opcode  = instr[6:0];
    assign funct3  = instr[14:12];
    assign funct7  = instr[31:25];
    assign alt     = (funct7 == 7'b0100000);
    assign f7_zero = (funct7 == 7'b0000000);
    assign f7_ok   = f7_zero | alt;

    // ALU op for OP / OP-IMM by funct3 (SUB/SRA chosen with `alt`).
    logic [3:0] arith_op;
    always_comb begin
        case (funct3)
            3'b000:  arith_op = `ALU_ADD;
            3'b001:  arith_op = `ALU_SLL;
            3'b010:  arith_op = `ALU_SLT;
            3'b011:  arith_op = `ALU_SLTU;
            3'b100:  arith_op = `ALU_XOR;
            3'b101:  arith_op = `ALU_SRL;
            3'b110:  arith_op = `ALU_OR;
            default: arith_op = `ALU_AND;
        endcase
    end

    logic valid;

    always_comb begin
        imm_sel   = `IMM_I;
        alu_op    = `ALU_ADD;
        a_sel     = `A_RS1;
        b_sel     = `B_RS2;
        reg_write = 1'b0;
        mem_read  = 1'b0;
        mem_write = 1'b0;
        wb_sel    = `WB_ALU;
        branch    = 1'b0;
        jal       = 1'b0;
        jalr      = 1'b0;
        halt      = 1'b0;
        valid     = 1'b0;

        case (opcode)
            `OPC_LUI: begin
                valid = 1'b1;
                imm_sel = `IMM_U; a_sel = `A_ZERO; b_sel = `B_IMM;
                reg_write = 1'b1;
            end
            `OPC_AUIPC: begin
                valid = 1'b1;
                imm_sel = `IMM_U; a_sel = `A_PC; b_sel = `B_IMM;
                reg_write = 1'b1;
            end
            `OPC_JAL: begin
                valid = 1'b1;
                imm_sel = `IMM_J; a_sel = `A_PC; b_sel = `B_IMM;
                reg_write = 1'b1; wb_sel = `WB_PC4; jal = 1'b1;
            end
            `OPC_JALR: begin
                valid = (funct3 == 3'b000);
                b_sel = `B_IMM;
                reg_write = 1'b1; wb_sel = `WB_PC4; jalr = 1'b1;
            end
            `OPC_BRANCH: begin
                valid = (funct3 != 3'b010) && (funct3 != 3'b011);
                imm_sel = `IMM_B; a_sel = `A_PC; b_sel = `B_IMM;
                branch = 1'b1;
            end
            `OPC_LOAD: begin
                // lb lh lw lbu lhu
                valid = (funct3 != 3'b011) && (funct3 != 3'b110) &&
                        (funct3 != 3'b111);
                b_sel = `B_IMM;
                reg_write = 1'b1; mem_read = 1'b1; wb_sel = `WB_MEM;
            end
            `OPC_STORE: begin
                // sb sh sw
                valid = (funct3 == 3'b000) || (funct3 == 3'b001) ||
                        (funct3 == 3'b010);
                imm_sel = `IMM_S; b_sel = `B_IMM;
                mem_write = 1'b1;
            end
            `OPC_OP_IMM: begin
                b_sel = `B_IMM; reg_write = 1'b1;
                alu_op = arith_op;
                if (funct3 == 3'b001)           // slli
                    valid = f7_zero;
                else if (funct3 == 3'b101) begin // srli / srai
                    valid = f7_ok;
                    if (alt) alu_op = `ALU_SRA;
                end else
                    valid = 1'b1;
            end
            `OPC_OP: begin
                reg_write = 1'b1;
                alu_op = arith_op;
                if (alt) begin
                    // Only SUB and SRA use the alternate encoding.
                    valid = (funct3 == 3'b000) || (funct3 == 3'b101);
                    alu_op = (funct3 == 3'b000) ? `ALU_SUB : `ALU_SRA;
                end else
                    valid = f7_zero;
            end
            `OPC_MISC_MEM: begin
                valid = (funct3 == 3'b000);   // FENCE: no-op here
            end
            `OPC_SYSTEM: begin
                // ECALL (0x00000073) and EBREAK (0x00100073) only.
                valid = (instr == 32'h0000_0073) || (instr == 32'h0010_0073);
                halt  = valid;
            end
            default: valid = 1'b0;
        endcase

        if (!valid) begin
            // No architectural side effects from an illegal instruction.
            reg_write = 1'b0;
            mem_read  = 1'b0;
            mem_write = 1'b0;
            branch    = 1'b0;
            jal       = 1'b0;
            jalr      = 1'b0;
            halt      = 1'b0;
        end
    end

    assign illegal = ~valid;
endmodule
