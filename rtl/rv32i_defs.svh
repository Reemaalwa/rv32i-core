// Shared constants for the rv32i-core design.
`ifndef RV32I_DEFS_SVH
`define RV32I_DEFS_SVH

// ALU operation select (4 bits)
`define ALU_ADD  4'd0
`define ALU_SUB  4'd1
`define ALU_AND  4'd2
`define ALU_OR   4'd3
`define ALU_XOR  4'd4
`define ALU_SLL  4'd5
`define ALU_SRL  4'd6
`define ALU_SRA  4'd7
`define ALU_SLT  4'd8
`define ALU_SLTU 4'd9

// Immediate format select (3 bits)
`define IMM_I 3'd0
`define IMM_S 3'd1
`define IMM_B 3'd2
`define IMM_U 3'd3
`define IMM_J 3'd4

// Major opcodes (instr[6:0])
`define OPC_LOAD     7'b0000011
`define OPC_MISC_MEM 7'b0001111
`define OPC_OP_IMM   7'b0010011
`define OPC_AUIPC    7'b0010111
`define OPC_STORE    7'b0100011
`define OPC_OP       7'b0110011
`define OPC_LUI      7'b0110111
`define OPC_BRANCH   7'b1100011
`define OPC_JALR     7'b1100111
`define OPC_JAL      7'b1101111
`define OPC_SYSTEM   7'b1110011

// ALU operand A select (2 bits)
`define A_RS1  2'd0
`define A_PC   2'd1
`define A_ZERO 2'd2

// ALU operand B select (1 bit)
`define B_RS2 1'b0
`define B_IMM 1'b1

// Register write-back select (2 bits)
`define WB_ALU 2'd0
`define WB_MEM 2'd1
`define WB_PC4 2'd2

// Pipeline forwarding select (2 bits), see forward.sv
`define FWD_NONE 2'd0
`define FWD_MEM  2'd1
`define FWD_WB   2'd2

`endif
