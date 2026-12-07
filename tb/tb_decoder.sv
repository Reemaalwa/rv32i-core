// Self-checking decoder / control unit testbench.
//
// The reference is a table of every RV32I instruction as a (mask, match)
// pair, in the style of the riscv-opcodes project, each with its expected
// control vector written out by hand. This is a different formulation from
// the RTL's nested case statements, so a shared mistake is unlikely.
//
//   1. Directed: each instruction with random register/immediate fields.
//   2. Sweep: every opcode x funct3 with several funct7 values (4 random
//      words each, so other fields vary too), plus random
//      32-bit words. A word matching a table entry must decode to that
//      entry's controls; anything else must be flagged illegal with no
//      side effects (no register/memory write, no branch/jump/halt).
`include "rv32i_defs.svh"

module tb_decoder;
    logic [31:0] instr;
    logic [2:0]  imm_sel;
    logic [3:0]  alu_op;
    logic [1:0]  a_sel, wb_sel;
    logic        b_sel, reg_write, mem_read, mem_write;
    logic        branch, jal, jalr, halt, illegal;
    int          errors = 0;
    int          checks = 0;
    int          seed   = 32'hDEC0_DE00;

    decoder dut (.instr(instr), .imm_sel(imm_sel), .alu_op(alu_op),
                 .a_sel(a_sel), .b_sel(b_sel), .reg_write(reg_write),
                 .mem_read(mem_read), .mem_write(mem_write),
                 .wb_sel(wb_sel), .branch(branch), .jal(jal), .jalr(jalr),
                 .halt(halt), .illegal(illegal));

    // Packed control vector:
    // {imm_sel[3], alu_op[4], a_sel[2], b_sel, reg_write, mem_read,
    //  mem_write, wb_sel[2], branch, jal, jalr, halt, illegal} = 20 bits
    function automatic logic [19:0] C(
        input logic [2:0] im, input logic [3:0] op, input logic [1:0] a,
        input logic b, input logic rw, input logic mr, input logic mw,
        input logic [1:0] wb, input logic br, input logic jl,
        input logic jr, input logic ht);
        return {im, op, a, b, rw, mr, mw, wb, br, jl, jr, ht, 1'b0};
    endfunction

    // Bits that must be 0 for an illegal instruction:
    // reg_write, mem_read, mem_write, branch, jal, jalr, halt, plus illegal=1.
    localparam logic [19:0] SIDE_EFFECT_MASK = 20'b000_0000_00_0_1_1_1_00_1_1_1_1_1;
    localparam logic [19:0] ILLEGAL_EXPECT   = 20'b000_0000_00_0_0_0_0_00_0_0_0_0_1;

    string       name  [0:63];
    logic [31:0] mask  [0:63];
    logic [31:0] match [0:63];
    logic [19:0] ctl   [0:63];
    int          n = 0;

    task automatic add(input string nm, input logic [31:0] mk,
                       input logic [31:0] mt, input logic [19:0] c);
        name[n] = nm; mask[n] = mk; match[n] = mt; ctl[n] = c; n++;
    endtask

    function automatic logic [19:0] got_vec();
        return {imm_sel, alu_op, a_sel, b_sel, reg_write, mem_read, mem_write,
                wb_sel, branch, jal, jalr, halt, illegal};
    endfunction

    // Index of the table entry matching w, or -1.
    function automatic int lookup(input logic [31:0] w);
        for (int i = 0; i < n; i++)
            if ((w & mask[i]) == match[i]) return i;
        return -1;
    endfunction

    task automatic check(input string tag, input logic [31:0] w);
        int idx;
        logic [19:0] got;
        instr = w;
        #1;
        got = got_vec();
        idx = lookup(w);
        checks++;
        if (idx >= 0) begin
            if (got !== ctl[idx]) begin
                errors++;
                $display("FAIL %s %s instr=%h: got %b, expected %b",
                         tag, name[idx], w, got, ctl[idx]);
            end
        end else if ((got & SIDE_EFFECT_MASK) !== ILLEGAL_EXPECT) begin
            errors++;
            $display("FAIL %s illegal instr=%h: got %b (side effects/illegal)",
                     tag, w, got);
        end
    endtask

    logic [19:0] c_br, c_ld, c_st;

    initial begin
        c_br = C(`IMM_B, `ALU_ADD, `A_PC,  `B_IMM, 0, 0, 0, `WB_ALU, 1, 0, 0, 0);
        c_ld = C(`IMM_I, `ALU_ADD, `A_RS1, `B_IMM, 1, 1, 0, `WB_MEM, 0, 0, 0, 0);
        c_st = C(`IMM_S, `ALU_ADD, `A_RS1, `B_IMM, 0, 0, 1, `WB_ALU, 0, 0, 0, 0);

        add("lui",   32'h0000_007F, 32'h0000_0037,
            C(`IMM_U, `ALU_ADD, `A_ZERO, `B_IMM, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("auipc", 32'h0000_007F, 32'h0000_0017,
            C(`IMM_U, `ALU_ADD, `A_PC, `B_IMM, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("jal",   32'h0000_007F, 32'h0000_006F,
            C(`IMM_J, `ALU_ADD, `A_PC, `B_IMM, 1, 0, 0, `WB_PC4, 0, 1, 0, 0));
        add("jalr",  32'h0000_707F, 32'h0000_0067,
            C(`IMM_I, `ALU_ADD, `A_RS1, `B_IMM, 1, 0, 0, `WB_PC4, 0, 0, 1, 0));

        add("beq",  32'h0000_707F, 32'h0000_0063, c_br);
        add("bne",  32'h0000_707F, 32'h0000_1063, c_br);
        add("blt",  32'h0000_707F, 32'h0000_4063, c_br);
        add("bge",  32'h0000_707F, 32'h0000_5063, c_br);
        add("bltu", 32'h0000_707F, 32'h0000_6063, c_br);
        add("bgeu", 32'h0000_707F, 32'h0000_7063, c_br);

        add("lb",  32'h0000_707F, 32'h0000_0003, c_ld);
        add("lh",  32'h0000_707F, 32'h0000_1003, c_ld);
        add("lw",  32'h0000_707F, 32'h0000_2003, c_ld);
        add("lbu", 32'h0000_707F, 32'h0000_4003, c_ld);
        add("lhu", 32'h0000_707F, 32'h0000_5003, c_ld);

        add("sb", 32'h0000_707F, 32'h0000_0023, c_st);
        add("sh", 32'h0000_707F, 32'h0000_1023, c_st);
        add("sw", 32'h0000_707F, 32'h0000_2023, c_st);

        add("addi",  32'h0000_707F, 32'h0000_0013,
            C(`IMM_I, `ALU_ADD,  `A_RS1, `B_IMM, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("slti",  32'h0000_707F, 32'h0000_2013,
            C(`IMM_I, `ALU_SLT,  `A_RS1, `B_IMM, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("sltiu", 32'h0000_707F, 32'h0000_3013,
            C(`IMM_I, `ALU_SLTU, `A_RS1, `B_IMM, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("xori",  32'h0000_707F, 32'h0000_4013,
            C(`IMM_I, `ALU_XOR,  `A_RS1, `B_IMM, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("ori",   32'h0000_707F, 32'h0000_6013,
            C(`IMM_I, `ALU_OR,   `A_RS1, `B_IMM, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("andi",  32'h0000_707F, 32'h0000_7013,
            C(`IMM_I, `ALU_AND,  `A_RS1, `B_IMM, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("slli",  32'hFE00_707F, 32'h0000_1013,
            C(`IMM_I, `ALU_SLL,  `A_RS1, `B_IMM, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("srli",  32'hFE00_707F, 32'h0000_5013,
            C(`IMM_I, `ALU_SRL,  `A_RS1, `B_IMM, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("srai",  32'hFE00_707F, 32'h4000_5013,
            C(`IMM_I, `ALU_SRA,  `A_RS1, `B_IMM, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));

        add("add",  32'hFE00_707F, 32'h0000_0033,
            C(`IMM_I, `ALU_ADD,  `A_RS1, `B_RS2, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("sub",  32'hFE00_707F, 32'h4000_0033,
            C(`IMM_I, `ALU_SUB,  `A_RS1, `B_RS2, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("sll",  32'hFE00_707F, 32'h0000_1033,
            C(`IMM_I, `ALU_SLL,  `A_RS1, `B_RS2, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("slt",  32'hFE00_707F, 32'h0000_2033,
            C(`IMM_I, `ALU_SLT,  `A_RS1, `B_RS2, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("sltu", 32'hFE00_707F, 32'h0000_3033,
            C(`IMM_I, `ALU_SLTU, `A_RS1, `B_RS2, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("xor",  32'hFE00_707F, 32'h0000_4033,
            C(`IMM_I, `ALU_XOR,  `A_RS1, `B_RS2, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("srl",  32'hFE00_707F, 32'h0000_5033,
            C(`IMM_I, `ALU_SRL,  `A_RS1, `B_RS2, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("sra",  32'hFE00_707F, 32'h4000_5033,
            C(`IMM_I, `ALU_SRA,  `A_RS1, `B_RS2, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("or",   32'hFE00_707F, 32'h0000_6033,
            C(`IMM_I, `ALU_OR,   `A_RS1, `B_RS2, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("and",  32'hFE00_707F, 32'h0000_7033,
            C(`IMM_I, `ALU_AND,  `A_RS1, `B_RS2, 1, 0, 0, `WB_ALU, 0, 0, 0, 0));

        add("fence",  32'h0000_707F, 32'h0000_000F,
            C(`IMM_I, `ALU_ADD, `A_RS1, `B_RS2, 0, 0, 0, `WB_ALU, 0, 0, 0, 0));
        add("ecall",  32'hFFFF_FFFF, 32'h0000_0073,
            C(`IMM_I, `ALU_ADD, `A_RS1, `B_RS2, 0, 0, 0, `WB_ALU, 0, 0, 0, 1));
        add("ebreak", 32'hFFFF_FFFF, 32'h0010_0073,
            C(`IMM_I, `ALU_ADD, `A_RS1, `B_RS2, 0, 0, 0, `WB_ALU, 0, 0, 0, 1));

        if (n != 40) $fatal(1, "table has %0d entries, expected 40", n);

        // 1. Directed: every instruction with random free fields.
        for (int i = 0; i < n; i++)
            repeat (200)
                check("directed", ($urandom(seed) & ~mask[i]) | match[i]);

        // A few real encodings, plus known-illegal ones.
        check("real", 32'h0000_0013);   // nop (addi x0,x0,0)
        check("real", 32'h4020_80B3);   // sub x1,x1,x2
        check("real", 32'h4010_D093);   // srai x1,x1,1
        check("real", 32'h0000_8067);   // ret (jalr x0,0(x1))
        check("illegal", 32'h0000_0000);  // all zeros is defined illegal
        check("illegal", 32'hFFFF_FFFF);
        check("illegal", 32'h0200_00B3);  // mul (RV32M, not supported)
        check("illegal", 32'h3000_2073);  // csrrs (no CSRs)
        check("illegal", 32'h0000_100F);  // fence.i (Zifencei)
        check("illegal", 32'h0200_1093);  // slli with imm[5]=1 (RV64 only)
        check("illegal", 32'h1050_0073);  // wfi

        // 2. Sweep: all opcodes x funct3 x interesting funct7, random rest.
        for (int op = 0; op < 128; op++)
            for (int f3 = 0; f3 < 8; f3++)
                for (int k = 0; k < 24; k++) begin
                    logic [31:0] w;
                    logic [6:0]  f7;
                    case (k % 6)
                        0: f7 = 7'h00;
                        1: f7 = 7'h20;
                        2: f7 = 7'h01;
                        3: f7 = 7'h7F;
                        default: f7 = $urandom(seed);
                    endcase
                    w = $urandom(seed);
                    w[6:0] = op[6:0]; w[14:12] = f3[2:0]; w[31:25] = f7;
                    check("sweep", w);
                end

        // Random words, with the low two bits forced to 11 half the time.
        repeat (20000) begin
            logic [31:0] w;
            w = $urandom(seed);
            if ($urandom(seed) % 2) w[1:0] = 2'b11;
            check("random", w);
        end

        if (errors == 0)
            $display("PASS tb_decoder (%0d checks)", checks);
        else
            $fatal(1, "tb_decoder: %0d errors", errors);
        $finish;
    end
endmodule
