// Single-cycle core: R-type and I-type ALU instruction test.
//
// The testbench builds programs from an abstract instruction list
// (op, rd, rs1, rs2, imm), encodes them into instruction memory, runs the
// core one instruction per clock and, after every cycle, compares the whole
// register file and the PC against a reference model that executes the same
// abstract list. Encoding mistakes in the testbench show up as mismatches
// too, because the model never looks at the encoded bits.
//
// 1. A directed program with hand-computed expected values.
// 2. Random programs covering all 19 ALU instructions, with x0 as source and
//    destination, shift amounts 0..31 and immediates over the full 12 bits.
module tb_core_sc_alu;
    localparam int IMEM_WORDS = 1024;

    typedef enum int {
        ADD, SUB, SLL, SLT, SLTU, XOR, SRL, SRA, OR, AND,
        ADDI, SLTI, SLTIU, XORI, ORI, ANDI, SLLI, SRLI, SRAI, NUM_OPS
    } op_t;

    logic        clk = 0, rst = 1;
    logic [31:0] imem_addr, imem_rdata;
    int errors = 0, checks = 0;
    int seed = 32'hC0DE_0009;

    core_sc dut (.clk(clk), .rst(rst), .imem_addr(imem_addr),
                 .imem_rdata(imem_rdata));
    imem #(.DEPTH(IMEM_WORDS)) im (.addr(imem_addr), .rdata(imem_rdata));

    always #5 clk = ~clk;

    // ---- encoding ------------------------------------------------------------
    function automatic logic [31:0] r_type(input logic [6:0] f7,
            input logic [4:0] rs2, input logic [4:0] rs1, input logic [2:0] f3,
            input logic [4:0] rd);
        return {f7, rs2, rs1, f3, rd, 7'b0110011};
    endfunction

    function automatic logic [31:0] i_type(input logic [11:0] imm,
            input logic [4:0] rs1, input logic [2:0] f3, input logic [4:0] rd);
        return {imm, rs1, f3, rd, 7'b0010011};
    endfunction

    function automatic logic [31:0] encode(input op_t op, input logic [4:0] rd,
            input logic [4:0] rs1, input logic [4:0] rs2, input logic [11:0] imm);
        case (op)
            ADD:   return r_type(7'h00, rs2, rs1, 3'b000, rd);
            SUB:   return r_type(7'h20, rs2, rs1, 3'b000, rd);
            SLL:   return r_type(7'h00, rs2, rs1, 3'b001, rd);
            SLT:   return r_type(7'h00, rs2, rs1, 3'b010, rd);
            SLTU:  return r_type(7'h00, rs2, rs1, 3'b011, rd);
            XOR:   return r_type(7'h00, rs2, rs1, 3'b100, rd);
            SRL:   return r_type(7'h00, rs2, rs1, 3'b101, rd);
            SRA:   return r_type(7'h20, rs2, rs1, 3'b101, rd);
            OR:    return r_type(7'h00, rs2, rs1, 3'b110, rd);
            AND:   return r_type(7'h00, rs2, rs1, 3'b111, rd);
            ADDI:  return i_type(imm, rs1, 3'b000, rd);
            SLTI:  return i_type(imm, rs1, 3'b010, rd);
            SLTIU: return i_type(imm, rs1, 3'b011, rd);
            XORI:  return i_type(imm, rs1, 3'b100, rd);
            ORI:   return i_type(imm, rs1, 3'b110, rd);
            ANDI:  return i_type(imm, rs1, 3'b111, rd);
            SLLI:  return i_type({7'h00, imm[4:0]}, rs1, 3'b001, rd);
            SRLI:  return i_type({7'h00, imm[4:0]}, rs1, 3'b101, rd);
            SRAI:  return i_type({7'h20, imm[4:0]}, rs1, 3'b101, rd);
            default: return 32'd0;
        endcase
    endfunction

    // ---- reference model ---------------------------------------------------
    logic [31:0] model_regs [0:31];
    logic [31:0] model_pc;

    function automatic logic [31:0] sra32(input logic [31:0] x, input int n);
        logic [31:0] r;
        r = x;
        for (int k = 0; k < n; k++) r = {r[31], r[31:1]};
        return r;
    endfunction

    function automatic logic signed_lt(input logic [31:0] x, input logic [31:0] y);
        if (x[31] != y[31]) return x[31];   // negative < non-negative
        return x < y;
    endfunction

    task automatic model_exec(input op_t op, input logic [4:0] rd,
            input logic [4:0] rs1, input logic [4:0] rs2, input logic [11:0] imm);
        logic [31:0] a, b, i, r;
        a = model_regs[rs1];
        b = model_regs[rs2];
        i = {{20{imm[11]}}, imm};
        case (op)
            ADD:   r = a + b;
            SUB:   r = a - b;
            SLL:   r = a << b[4:0];
            SLT:   r = signed_lt(a, b);
            SLTU:  r = a < b;
            XOR:   r = a ^ b;
            SRL:   r = a >> b[4:0];
            SRA:   r = sra32(a, b[4:0]);
            OR:    r = a | b;
            AND:   r = a & b;
            ADDI:  r = a + i;
            SLTI:  r = signed_lt(a, i);
            SLTIU: r = a < i;
            XORI:  r = a ^ i;
            ORI:   r = a | i;
            ANDI:  r = a & i;
            SLLI:  r = a << imm[4:0];
            SRLI:  r = a >> imm[4:0];
            SRAI:  r = sra32(a, imm[4:0]);
            default: r = 32'hX;
        endcase
        if (rd != 0) model_regs[rd] = r;
        model_pc = model_pc + 4;
    endtask

    // ---- program storage ---------------------------------------------------
    op_t         p_op  [0:IMEM_WORDS-1];
    logic [4:0]  p_rd  [0:IMEM_WORDS-1];
    logic [4:0]  p_rs1 [0:IMEM_WORDS-1];
    logic [4:0]  p_rs2 [0:IMEM_WORDS-1];
    logic [11:0] p_imm [0:IMEM_WORDS-1];
    int          p_len;

    task automatic emit(input op_t op, input int rd, input int rs1,
                        input int rs2, input int imm);
        p_op[p_len] = op;  p_rd[p_len] = 5'(rd);  p_rs1[p_len] = 5'(rs1);
        p_rs2[p_len] = 5'(rs2);  p_imm[p_len] = 12'(imm);
        im.mem[p_len] = encode(op, 5'(rd), 5'(rs1), 5'(rs2), 12'(imm));
        p_len++;
    endtask

    function automatic logic [31:0] dut_reg(input int r);
        return (r == 0) ? 32'd0 : dut.rf.regs[r];
    endfunction

    task automatic compare_state(input string tag, input int step);
        op_t op;
        op = op_t'(p_op[step]);    // Icarus: .name() needs a plain enum variable
        checks++;
        if (dut.pc !== model_pc) begin
            errors++;
            $display("FAIL %s step %0d: pc=%h, expected %h", tag, step,
                     dut.pc, model_pc);
        end
        for (int r = 1; r < 32; r++) begin
            checks++;
            if (dut_reg(r) !== model_regs[r]) begin
                errors++;
                $display("FAIL %s step %0d (%s): x%0d=%h, expected %h", tag,
                         step, op.name(), r, dut_reg(r), model_regs[r]);
            end
        end
    endtask

    // Reset the core, then run the loaded program and check every cycle.
    task automatic run_program(input string tag);
        for (int r = 0; r < 32; r++) model_regs[r] = 32'd0;
        model_pc = 32'd0;
        rst = 1;
        @(posedge clk); @(posedge clk);
        @(negedge clk) rst = 0;
        compare_state(tag, 0);
        for (int s = 0; s < p_len; s++) begin
            @(posedge clk);
            model_exec(p_op[s], p_rd[s], p_rs1[s], p_rs2[s], p_imm[s]);
            @(negedge clk);
            compare_state(tag, s);
        end
    endtask

    task automatic clear_imem();
        for (int i = 0; i < IMEM_WORDS; i++) im.mem[i] = 32'd0;
        p_len = 0;
    endtask

    task automatic expect_reg(input int r, input logic [31:0] v);
        checks++;
        if (dut_reg(r) !== v) begin
            errors++;
            $display("FAIL directed: x%0d=%h, expected %h", r, dut_reg(r), v);
        end
    endtask

    initial begin
        #1;     // let imem's own initial block finish clearing memory

        // ---- 1. directed program, expected values worked out by hand ------
        clear_imem();
        emit(ADDI, 1, 0, 0, 5);           // x1 = 5
        emit(ADDI, 2, 0, 0, 10);          // x2 = 10
        emit(ADD,  3, 1, 2, 0);           // x3 = 15
        emit(SUB,  4, 3, 1, 0);           // x4 = 10
        emit(ADDI, 5, 0, 0, -1);          // x5 = 0xffffffff
        emit(SRLI, 6, 5, 0, 28);          // x6 = 0xf
        emit(SRAI, 7, 5, 0, 28);          // x7 = 0xffffffff
        emit(SLLI, 8, 1, 0, 31);          // x8 = 0x80000000
        emit(SRA,  9, 8, 4, 0);           // x9 = 0x80000000 >>> 10 = 0xffe00000
        emit(SLT, 10, 8, 1, 0);           // INT_MIN < 5 -> 1
        emit(SLTU,11, 8, 1, 0);           // 0x80000000 <u 5 -> 0
        emit(SLTIU,12, 1, 0, -1);         // 5 <u 0xffffffff -> 1
        emit(XORI,13, 3, 0, -1);          // ~15 = 0xfffffff0
        emit(ANDI,14, 13, 0, 12'h0ff);    // 0xf0
        emit(ORI, 15, 14, 0, 12'h00f);    // 0xff
        emit(ADDI, 0, 0, 0, 123);         // write to x0 ignored
        emit(ADD, 16, 0, 0, 0);           // x16 = 0
        emit(SLL, 17, 1, 8, 0);           // shift by 0x80000000[4:0]=0 -> 5
        run_program("directed");
        // Hand-computed values (the per-cycle model check runs as well).
        expect_reg(1, 32'd5);         expect_reg(2, 32'd10);
        expect_reg(3, 32'd15);        expect_reg(4, 32'd10);
        expect_reg(5, 32'hFFFF_FFFF); expect_reg(6, 32'h0000_000F);
        expect_reg(7, 32'hFFFF_FFFF); expect_reg(8, 32'h8000_0000);
        expect_reg(9, 32'hFFE0_0000); expect_reg(10, 32'd1);
        expect_reg(11, 32'd0);        expect_reg(12, 32'd1);
        expect_reg(13, 32'hFFFF_FFF0); expect_reg(14, 32'h0000_00F0);
        expect_reg(15, 32'h0000_00FF); expect_reg(16, 32'd0);
        expect_reg(17, 32'd5);
        checks++;
        if (dut.pc !== 32'd72) begin
            errors++;
            $display("FAIL directed: pc=%h, expected 0x48", dut.pc);
        end

        // ---- 2. random programs --------------------------------------------
        for (int prog = 0; prog < 8; prog++) begin
            clear_imem();
            // Seed registers with addi so later ops see varied values.
            for (int r = 1; r < 32; r++)
                emit(ADDI, r, 0, 0, $urandom(seed));
            while (p_len < IMEM_WORDS - 1) begin
                op_t op;
                op = op_t'($urandom(seed) % NUM_OPS);
                // Mostly real registers; x0 appears as rd/rs about 1 in 16.
                emit(op, $urandom(seed) % 32, $urandom(seed) % 32,
                     $urandom(seed) % 32, $urandom(seed));
            end
            run_program($sformatf("random%0d", prog));
        end

        if (errors == 0)
            $display("PASS tb_core_sc_alu (%0d checks)", checks);
        else
            $fatal(1, "tb_core_sc_alu: %0d errors", errors);
        $finish;
    end
endmodule
