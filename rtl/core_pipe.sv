// 5-stage pipelined RV32I core: IF -> ID -> EX -> MEM -> WB.
//
// Same memory interface as core_sc, so the same testbenches and memories
// sit behind it. Each stage hands its results to the next through a
// pipeline register with a valid bit; an invalid entry is a bubble and
// has every side effect (register write, store, redirect, halt) gated off.
//
//   IF   pc -> imem; pc <- pc + 4, or the EX-stage redirect target
//   ID   decode, immediate, register-file read
//   EX   ALU, branch comparator, branch/jump target and redirect
//   MEM  data-memory access (loads return combinationally)
//   WB   register-file write
//
//         +----+ if_id +----+ id_ex +----+ ex_mem +-----+ mem_wb +----+
//   pc -> | IF |-[ ]-->| ID |-[ ]-->| EX |-[  ]-->| MEM |-[  ]-->| WB |
//    ^    +----+       +----+       +----+        +-----+        +----+
//    |                    ^ regfile read  |                         |
//    +---------- redirect (taken branch, JAL, JALR) from EX         |
//                         +------------- regfile write -------------+
//
// Data hazards: a result reaches a dependent instruction by
//   - forwarding MEM -> EX   (the very next instruction),
//   - forwarding WB  -> EX   (two instructions later; also load data),
//   - the register file's write-before-read bypass, WB -> ID (three later),
//   - the register file itself after that.
// Load data is only forwarded from WB, so an instruction that uses a
// loaded register right after the load is held in ID for one cycle by the
// hazard unit (hazard.sv): PC and IF/ID hold, a bubble enters EX.
//
// Control hazards: branches and jumps resolve in EX. By then the next two
// sequential instructions are already in IF and ID; when EX redirects the
// PC (taken branch, JAL, JALR) both are flushed (IF/ID and ID/EX become
// bubbles), so a taken branch or jump costs two cycles and a not-taken
// branch costs none (the core predicts not-taken). A wrong-path ECALL in
// ID is flushed too and does not stop fetch.
//
// Halting: when ECALL/EBREAK reaches ID, fetch stops for good (the PC
// freezes and bubbles enter ID), so nothing after it can change state.
// When it reaches WB every older instruction has finished; `halt` goes
// high and the MEM/WB register holds it there until reset. halt_pc is the
// address of the halting instruction.
`include "rv32i_defs.svh"

module core_pipe (
    input  logic        clk,
    input  logic        rst,          // synchronous; empties the pipeline
    output logic [31:0] imem_addr,
    input  logic [31:0] imem_rdata,
    output logic [31:0] dmem_addr,
    output logic [31:0] dmem_wdata,
    output logic [2:0]  dmem_funct3,
    output logic        dmem_we,
    output logic        dmem_re,
    input  logic [31:0] dmem_rdata,
    output logic        halt,         // ECALL/EBREAK retired
    output logic [31:0] halt_pc
);
    // ======================================================================
    // IF
    // ======================================================================
    logic [31:0] pc;
    logic        fetch_stop;           // a halt instruction has been decoded
    logic        redirect;             // from EX
    logic [31:0] redirect_pc;

    assign imem_addr = pc;

    // IF/ID
    logic        id_valid;
    logic [31:0] id_pc, id_instr;

    // ======================================================================
    // ID
    // ======================================================================
    logic [2:0] d_imm_sel;
    logic [3:0] d_alu_op;
    logic [1:0] d_a_sel, d_wb_sel;
    logic       d_b_sel, d_reg_write, d_mem_read, d_mem_write;
    logic       d_branch, d_jal, d_jalr, d_halt, d_illegal;

    decoder dec (
        .instr(id_instr), .imm_sel(d_imm_sel), .alu_op(d_alu_op),
        .a_sel(d_a_sel), .b_sel(d_b_sel), .reg_write(d_reg_write),
        .mem_read(d_mem_read), .mem_write(d_mem_write), .wb_sel(d_wb_sel),
        .branch(d_branch), .jal(d_jal), .jalr(d_jalr), .halt(d_halt),
        .illegal(d_illegal)
    );

    logic [4:0]  id_rs1, id_rs2, id_rd;
    assign id_rs1 = id_instr[19:15];
    assign id_rs2 = id_instr[24:20];
    assign id_rd  = id_instr[11:7];

    logic [31:0] id_imm;
    immgen ig (.instr(id_instr), .sel(d_imm_sel), .imm(id_imm));

    // WB-stage write port (declared here, driven below)
    logic        wb_valid, wb_reg_write;
    logic [4:0]  wb_rd;
    logic [31:0] wb_val;

    logic [31:0] id_rs1_val, id_rs2_val;
    // Write-before-read bypass: an instruction in ID sees the value the WB
    // stage is writing this cycle.
    regfile #(.BYPASS(1'b1)) rf (
        .clk(clk), .rst(rst), .rs1(id_rs1), .rs2(id_rs2), .rd1(id_rs1_val),
        .rd2(id_rs2_val), .we(wb_valid && wb_reg_write), .rd(wb_rd),
        .wd(wb_val)
    );

    // ID/EX
    logic        ex_valid;
    logic        ex_mem_read;
    logic [4:0]  ex_rd;

    // Load-use stall: the instruction in ID reads the register a load in
    // EX is about to fetch from memory.
    logic        stall;
    hazard hz (
        .id_valid(id_valid), .id_instr(id_instr), .ex_valid(ex_valid),
        .ex_mem_read(ex_mem_read), .ex_rd(ex_rd), .load_use(stall)
    );
    logic [31:0] ex_pc, ex_instr, ex_rs1_val, ex_rs2_val, ex_imm;
    logic [4:0]  ex_rs1, ex_rs2;
    logic [3:0]  ex_alu_op;
    logic [1:0]  ex_a_sel, ex_wb_sel;
    logic        ex_b_sel, ex_reg_write, ex_mem_write;
    logic        ex_branch, ex_jal, ex_jalr, ex_halt;

    // ======================================================================
    // EX
    // ======================================================================
    logic [31:0] ex_a, ex_b, ex_y, ex_pc4;
    logic        ex_zero, ex_br_taken;

    // Forwarding: rs1/rs2 come from the instruction in MEM or WB when it
    // is writing that register, else from the value read in ID. Everything
    // in EX that uses rs1/rs2 (ALU, comparator, store data) sees the
    // forwarded value.
    logic [1:0]  fwd_a, fwd_b;
    logic [31:0] mem_fwd_val, ex_rs1_fwd, ex_rs2_fwd;
    logic        mem_valid, mem_reg_write;
    logic [4:0]  mem_rd;

    forward fw (
        .ex_rs1(ex_rs1), .ex_rs2(ex_rs2), .mem_valid(mem_valid),
        .mem_reg_write(mem_reg_write), .mem_rd(mem_rd), .wb_valid(wb_valid),
        .wb_reg_write(wb_reg_write), .wb_rd(wb_rd), .fwd_a(fwd_a),
        .fwd_b(fwd_b)
    );

    assign ex_rs1_fwd = (fwd_a == `FWD_MEM) ? mem_fwd_val :
                        (fwd_a == `FWD_WB)  ? wb_val      : ex_rs1_val;
    assign ex_rs2_fwd = (fwd_b == `FWD_MEM) ? mem_fwd_val :
                        (fwd_b == `FWD_WB)  ? wb_val      : ex_rs2_val;

    assign ex_a = (ex_a_sel == `A_PC)   ? ex_pc :
                  (ex_a_sel == `A_ZERO) ? 32'd0 : ex_rs1_fwd;
    assign ex_b = (ex_b_sel == `B_IMM)  ? ex_imm : ex_rs2_fwd;
    assign ex_pc4 = ex_pc + 32'd4;

    alu alu_i (.op(ex_alu_op), .a(ex_a), .b(ex_b), .y(ex_y), .zero(ex_zero));
    branch_cmp bc (.funct3(ex_instr[14:12]), .a(ex_rs1_fwd), .b(ex_rs2_fwd),
                   .taken(ex_br_taken));

    // The ALU computes every target (pc + imm, or rs1 + imm for JALR).
    assign redirect    = ex_valid &&
                         (ex_jal || ex_jalr || (ex_branch && ex_br_taken));
    assign redirect_pc = ex_jalr ? {ex_y[31:1], 1'b0} : ex_y;

    // EX/MEM (mem_valid, mem_reg_write, mem_rd declared above)
    logic [31:0] mem_pc, mem_instr, mem_y, mem_pc4, mem_rs2_val;
    logic [1:0]  mem_wb_sel;
    logic        mem_mem_read, mem_mem_write, mem_halt;

    // ======================================================================
    // MEM
    // ======================================================================
    assign dmem_addr   = mem_y;
    assign dmem_wdata  = mem_rs2_val;
    assign dmem_funct3 = mem_instr[14:12];
    assign dmem_we     = mem_valid && mem_mem_write;
    assign dmem_re     = mem_valid && mem_mem_read;

    // Value forwarded from MEM to EX: the ALU result or JAL/JALR link.
    // A load's data is not forwarded from here (it arrives late in the
    // cycle from memory); the load-use stall keeps a dependent instruction
    // out of EX until the load is in WB, so its data comes from there.
    assign mem_fwd_val = (mem_wb_sel == `WB_PC4) ? mem_pc4 : mem_y;

    logic [31:0] mem_result;
    assign mem_result = (mem_wb_sel == `WB_MEM) ? dmem_rdata : mem_fwd_val;

    // MEM/WB (the store fields are kept for the commit trace only)
    logic [31:0] wb_pc, wb_instr;
    logic        wb_halt;
    logic        wb_st_we;
    logic [31:0] wb_st_addr, wb_st_data;
    logic [2:0]  wb_st_funct3;

    // ======================================================================
    // WB
    // ======================================================================
    assign halt    = wb_valid && wb_halt;
    assign halt_pc = wb_pc;

    // ======================================================================
    // Pipeline registers
    // ======================================================================
    always_ff @(posedge clk) begin
        if (rst) begin
            pc         <= 32'd0;
            fetch_stop <= 1'b0;
            id_valid   <= 1'b0;
            ex_valid   <= 1'b0;
            mem_valid  <= 1'b0;
            wb_valid   <= 1'b0;
        end else begin
            // ---- IF -> ID ----
            // On a load-use stall the PC and IF/ID hold their contents.
            // (A stall and a redirect never coincide: a stall needs a load
            // in EX, and a load does not redirect.)
            if (redirect)        pc <= redirect_pc;
            else if (!stall && !fetch_stop && !(id_valid && d_halt))
                pc <= pc + 32'd4;
            // A halt in ID only counts if it is on the right path.
            if (id_valid && d_halt && !redirect) fetch_stop <= 1'b1;

            // A redirect flushes the wrong-path instruction being fetched
            // (it would enter ID) and the one in ID (it would enter EX).
            if (redirect)
                id_valid <= 1'b0;
            else if (!stall)
                id_valid <= !fetch_stop && !(id_valid && d_halt);
            if (!stall) begin
                id_pc    <= pc;
                id_instr <= imem_rdata;
            end

            // ---- ID -> EX (a bubble while ID is stalled or flushed) ----
            ex_valid     <= id_valid && !stall && !redirect;
            ex_pc        <= id_pc;
            ex_instr     <= id_instr;
            ex_rs1_val   <= id_rs1_val;
            ex_rs2_val   <= id_rs2_val;
            ex_imm       <= id_imm;
            ex_rs1       <= id_rs1;
            ex_rs2       <= id_rs2;
            ex_rd        <= id_rd;
            ex_alu_op    <= d_alu_op;
            ex_a_sel     <= d_a_sel;
            ex_b_sel     <= d_b_sel;
            ex_wb_sel    <= d_wb_sel;
            ex_reg_write <= d_reg_write;
            ex_mem_read  <= d_mem_read;
            ex_mem_write <= d_mem_write;
            ex_branch    <= d_branch;
            ex_jal       <= d_jal;
            ex_jalr      <= d_jalr;
            ex_halt      <= d_halt;

            // ---- EX -> MEM ----
            mem_valid     <= ex_valid;
            mem_pc        <= ex_pc;
            mem_instr     <= ex_instr;
            mem_y         <= ex_y;
            mem_pc4       <= ex_pc4;
            mem_rs2_val   <= ex_rs2_fwd;
            mem_rd        <= ex_rd;
            mem_wb_sel    <= ex_wb_sel;
            mem_reg_write <= ex_reg_write;
            mem_mem_read  <= ex_mem_read;
            mem_mem_write <= ex_mem_write;
            mem_halt      <= ex_halt;

            // ---- MEM -> WB (frozen once the halt instruction is there) ----
            if (!halt) begin
                wb_valid     <= mem_valid;
                wb_pc        <= mem_pc;
                wb_instr     <= mem_instr;
                wb_rd        <= mem_rd;
                wb_reg_write <= mem_reg_write;
                wb_val       <= mem_result;
                wb_halt      <= mem_halt;
                wb_st_we     <= dmem_we;
                wb_st_addr   <= dmem_addr;
                wb_st_data   <= dmem_wdata;
                wb_st_funct3 <= dmem_funct3;
            end
        end
    end
endmodule
