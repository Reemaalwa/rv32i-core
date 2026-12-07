// Single-cycle core testbench.
//
// Programs are described abstractly as (op, rd, rs1, rs2, imm) lists. The
// testbench encodes each list into instruction memory, runs the core, and
// after every clock compares the PC and all 31 registers with a reference
// model that executes the same abstract list (it never looks at the encoded
// bits, so encoding mistakes in the testbench show up as mismatches too).
// At the end of each program the whole data memory is compared with the
// model's byte array.
//
// The model fetches by PC (op index = pc / 4), so programs may contain
// control flow as soon as the core supports it.
//
// Sections:
//   1. directed ALU program with hand-computed values
//   2. directed load/store program with hand-computed values
//   3. directed branch program: every condition taken and not taken,
//      signed vs unsigned, a counted loop, far (> 2 KiB) offsets both ways
//   4. directed jump program: call/return with JAL/JALR, JAL with rd = x0,
//      odd JALR offset (bit 0 cleared), JALR with rd == rs1, far jumps
//   5. directed LUI/AUIPC program: upper-immediate edge values, AUIPC with
//      zero/positive/negative offsets, lui+addi constants, auipc+jalr
//   6. directed halt programs: ECALL after a FENCE (later instructions
//      never take effect), EBREAK reached through a taken branch
//   7. random programs: all ALU ops, LUI/AUIPC, FENCE, every load and
//      store width, forward branches and jumps, JALR, bounded countdown
//      loops, each ending in ECALL
//
// The `halt` output is checked every cycle, and after a halt the core must
// stay parked for several more cycles with nothing changing.
module tb_core_sc;
    localparam int IMEM_WORDS = 1024;
    localparam int DMEM_WORDS = 4096;
    localparam int DMEM_BYTES = DMEM_WORDS * 4;
    localparam int MAX_CYCLES = 20000;

    typedef enum int {
        ADD, SUB, SLL, SLT, SLTU, XOR, SRL, SRA, OR, AND,
        ADDI, SLTI, SLTIU, XORI, ORI, ANDI, SLLI, SRLI, SRAI,
        LB, LH, LW, LBU, LHU, SB, SH, SW,
        BEQ, BNE, BLT, BGE, BLTU, BGEU,
        JAL, JALR,
        LUI, AUIPC,
        ECALL, EBREAK, FENCE,
        NUM_OPS
    } op_t;

    // Ranges used by the random generator.
    localparam int FIRST_ALU = ADD, NUM_ALU = SRAI - ADD + 1;
    localparam int FIRST_LD  = LB,  NUM_LD  = LHU - LB + 1;
    localparam int FIRST_ST  = SB,  NUM_ST  = SW - SB + 1;
    localparam int FIRST_BR  = BEQ, NUM_BR  = BGEU - BEQ + 1;

    // Registers reserved in random programs: random instructions read them
    // but never write them.
    //   x27       countdown loop counter
    //   x28..x31  data-memory base pointers
    localparam int LOOP_REG   = 27;
    localparam int FIRST_BASE = 28;

    logic        clk = 0, rst = 1;
    logic [31:0] imem_addr, imem_rdata;
    logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;
    logic [2:0]  dmem_funct3;
    logic        dmem_we, dmem_re;
    logic        halt;
    int errors = 0, checks = 0;
    int n_taken = 0, n_not_taken = 0;     // coverage counts, from the model
    int n_jumps = 0, n_halts = 0;
    int seed = 32'hC0DE_0010;

    core_sc dut (
        .clk(clk), .rst(rst), .imem_addr(imem_addr), .imem_rdata(imem_rdata),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata),
        .dmem_funct3(dmem_funct3), .dmem_we(dmem_we), .dmem_re(dmem_re),
        .dmem_rdata(dmem_rdata), .halt(halt)
    );
    imem #(.DEPTH(IMEM_WORDS)) im (.addr(imem_addr), .rdata(imem_rdata));
    dmem #(.DEPTH(DMEM_WORDS)) dm (
        .clk(clk), .we(dmem_we), .funct3(dmem_funct3), .addr(dmem_addr),
        .wdata(dmem_wdata), .rdata(dmem_rdata)
    );

    always #5 clk = ~clk;

    // ---- encoding ------------------------------------------------------------
    function automatic logic [31:0] r_type(input logic [6:0] f7,
            input logic [4:0] rs2, input logic [4:0] rs1, input logic [2:0] f3,
            input logic [4:0] rd);
        return {f7, rs2, rs1, f3, rd, 7'b0110011};
    endfunction

    function automatic logic [31:0] i_type(input logic [11:0] imm,
            input logic [4:0] rs1, input logic [2:0] f3, input logic [4:0] rd,
            input logic [6:0] opc);
        return {imm, rs1, f3, rd, opc};
    endfunction

    function automatic logic [31:0] s_type(input logic [11:0] imm,
            input logic [4:0] rs2, input logic [4:0] rs1, input logic [2:0] f3);
        return {imm[11:5], rs2, rs1, f3, imm[4:0], 7'b0100011};
    endfunction

    // imm is the byte offset; bit 0 is not encoded.
    function automatic logic [31:0] b_type(input logic [12:0] imm,
            input logic [4:0] rs2, input logic [4:0] rs1, input logic [2:0] f3);
        return {imm[12], imm[10:5], rs2, rs1, f3, imm[4:1], imm[11],
                7'b1100011};
    endfunction

    // imm is the byte offset; bit 0 is not encoded.
    function automatic logic [31:0] j_type(input logic [20:0] imm,
            input logic [4:0] rd);
        return {imm[20], imm[10:1], imm[11], imm[19:12], rd, 7'b1101111};
    endfunction

    localparam logic [6:0] OPI = 7'b0010011, LD = 7'b0000011,
                           JR  = 7'b1100111;

    function automatic logic [31:0] encode(input op_t op, input logic [4:0] rd,
            input logic [4:0] rs1, input logic [4:0] rs2, input logic [31:0] imm);
        logic [11:0] i12;
        logic [12:0] i13;
        i12 = imm[11:0];
        i13 = imm[12:0];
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
            ADDI:  return i_type(i12, rs1, 3'b000, rd, OPI);
            SLTI:  return i_type(i12, rs1, 3'b010, rd, OPI);
            SLTIU: return i_type(i12, rs1, 3'b011, rd, OPI);
            XORI:  return i_type(i12, rs1, 3'b100, rd, OPI);
            ORI:   return i_type(i12, rs1, 3'b110, rd, OPI);
            ANDI:  return i_type(i12, rs1, 3'b111, rd, OPI);
            SLLI:  return i_type({7'h00, i12[4:0]}, rs1, 3'b001, rd, OPI);
            SRLI:  return i_type({7'h00, i12[4:0]}, rs1, 3'b101, rd, OPI);
            SRAI:  return i_type({7'h20, i12[4:0]}, rs1, 3'b101, rd, OPI);
            LB:    return i_type(i12, rs1, 3'b000, rd, LD);
            LH:    return i_type(i12, rs1, 3'b001, rd, LD);
            LW:    return i_type(i12, rs1, 3'b010, rd, LD);
            LBU:   return i_type(i12, rs1, 3'b100, rd, LD);
            LHU:   return i_type(i12, rs1, 3'b101, rd, LD);
            SB:    return s_type(i12, rs2, rs1, 3'b000);
            SH:    return s_type(i12, rs2, rs1, 3'b001);
            SW:    return s_type(i12, rs2, rs1, 3'b010);
            BEQ:   return b_type(i13, rs2, rs1, 3'b000);
            BNE:   return b_type(i13, rs2, rs1, 3'b001);
            BLT:   return b_type(i13, rs2, rs1, 3'b100);
            BGE:   return b_type(i13, rs2, rs1, 3'b101);
            BLTU:  return b_type(i13, rs2, rs1, 3'b110);
            BGEU:  return b_type(i13, rs2, rs1, 3'b111);
            JAL:   return j_type(imm[20:0], rd);
            JALR:  return i_type(i12, rs1, 3'b000, rd, JR);
            // U-type: imm holds the final value; its low 12 bits are dropped.
            LUI:   return {imm[31:12], rd, 7'b0110111};
            AUIPC: return {imm[31:12], rd, 7'b0010111};
            ECALL:  return 32'h0000_0073;
            EBREAK: return 32'h0010_0073;
            FENCE:  return 32'h0FF0_000F;       // fence iorw, iorw
            default: return 32'd0;
        endcase
    endfunction

    // ---- reference model ---------------------------------------------------
    logic [31:0] model_regs [0:31];
    logic [31:0] model_pc;
    logic [7:0]  model_mem  [0:DMEM_BYTES-1];
    logic        model_halted;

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

    // Out-of-range bytes read as 0 and ignore writes, like rtl/dmem.sv.
    function automatic logic [7:0] mbyte(input logic [31:0] a);
        return (a < DMEM_BYTES) ? model_mem[a] : 8'd0;
    endfunction

    task automatic mstore(input logic [31:0] a, input logic [7:0] b);
        if (a < DMEM_BYTES) model_mem[a] = b;
    endtask

    task automatic model_exec(input op_t op, input logic [4:0] rd,
            input logic [4:0] rs1, input logic [4:0] rs2, input logic [31:0] imm);
        logic [31:0] a, b, i, r, ea, boff, joff, next_pc;
        logic [7:0]  b0, b1;
        logic        wr, taken;
        a  = model_regs[rs1];
        b  = model_regs[rs2];
        i  = {{20{imm[11]}}, imm[11:0]};
        boff = {{19{imm[12]}}, imm[12:1], 1'b0};
        joff = {{11{imm[20]}}, imm[20:1], 1'b0};
        next_pc = model_pc + 4;
        ea = a + i;
        b0 = mbyte(ea);
        b1 = mbyte(ea + 1);
        wr = 1'b1;
        taken = 1'b0;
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
            LB:    r = {{24{b0[7]}}, b0};
            LBU:   r = {24'd0, b0};
            LH:    r = {{16{b1[7]}}, b1, b0};
            LHU:   r = {16'd0, b1, b0};
            LW:    r = {mbyte(ea + 3), mbyte(ea + 2), b1, b0};
            SB: begin
                wr = 1'b0;
                mstore(ea, b[7:0]);
            end
            SH: begin
                wr = 1'b0;
                mstore(ea, b[7:0]);  mstore(ea + 1, b[15:8]);
            end
            SW: begin
                wr = 1'b0;
                mstore(ea, b[7:0]);      mstore(ea + 1, b[15:8]);
                mstore(ea + 2, b[23:16]); mstore(ea + 3, b[31:24]);
            end
            BEQ:  begin wr = 1'b0; taken = (a == b);          end
            BNE:  begin wr = 1'b0; taken = (a != b);          end
            BLT:  begin wr = 1'b0; taken = signed_lt(a, b);   end
            BGE:  begin wr = 1'b0; taken = !signed_lt(a, b);  end
            BLTU: begin wr = 1'b0; taken = (a < b);           end
            BGEU: begin wr = 1'b0; taken = !(a < b);          end
            JAL: begin
                r = model_pc + 4;
                next_pc = model_pc + joff;
                n_jumps++;
            end
            JALR: begin
                r = model_pc + 4;               // rs1 was read above
                next_pc = (a + i) & ~32'd1;
                n_jumps++;
            end
            LUI:   r = {imm[31:12], 12'd0};
            AUIPC: r = model_pc + {imm[31:12], 12'd0};
            ECALL, EBREAK: begin         // halt: the pc stays put
                wr = 1'b0;
                next_pc = model_pc;
                model_halted = 1'b1;
                n_halts++;
            end
            FENCE: wr = 1'b0;
            default: r = 32'hX;
        endcase
        if (wr && rd != 0) model_regs[rd] = r;
        if (op >= FIRST_BR && op < FIRST_BR + NUM_BR) begin
            if (taken) n_taken++;
            else       n_not_taken++;
        end
        model_pc = taken ? model_pc + boff : next_pc;
    endtask

    // ---- program storage ---------------------------------------------------
    op_t         p_op  [0:IMEM_WORDS-1];
    logic [4:0]  p_rd  [0:IMEM_WORDS-1];
    logic [4:0]  p_rs1 [0:IMEM_WORDS-1];
    logic [4:0]  p_rs2 [0:IMEM_WORDS-1];
    logic [31:0] p_imm [0:IMEM_WORDS-1];
    bit          no_land [0:IMEM_WORDS-1];   // random-gen: not a jump target
    int          p_len;

    task automatic emit(input op_t op, input int rd, input int rs1,
                        input int rs2, input int imm);
        p_op[p_len] = op;  p_rd[p_len] = 5'(rd);  p_rs1[p_len] = 5'(rs1);
        p_rs2[p_len] = 5'(rs2);  p_imm[p_len] = imm;
        im.mem[p_len] = encode(op, 5'(rd), 5'(rs1), 5'(rs2), imm);
        p_len++;
    endtask

    // Patch the immediate of an already emitted instruction (forward labels).
    task automatic set_imm(input int idx, input int imm);
        op_t op;
        op = op_t'(p_op[idx]);
        p_imm[idx] = imm;
        im.mem[idx] = encode(op, p_rd[idx], p_rs1[idx], p_rs2[idx], imm);
    endtask

    function automatic logic [31:0] dut_reg(input int r);
        return (r == 0) ? 32'd0 : dut.rf.regs[r];
    endfunction

    // True when the model's current instruction is ECALL/EBREAK. Past the
    // end of the program the core fetches 0 (illegal), which never halts.
    function automatic logic model_at_halt();
        op_t cur;
        if (model_pc >= 4 * p_len) return 1'b0;
        cur = op_t'(p_op[model_pc / 4]);
        return cur == ECALL || cur == EBREAK;
    endfunction

    task automatic compare_state(input string tag, input int idx);
        op_t op;
        op = op_t'(p_op[idx]);     // Icarus: .name() needs a plain enum variable
        checks++;
        if (halt !== model_at_halt()) begin
            errors++;
            $display("FAIL %s after #%0d (%s): halt=%b, expected %b", tag, idx,
                     op.name(), halt, model_at_halt());
        end
        checks++;
        if (dut.pc !== model_pc) begin
            errors++;
            $display("FAIL %s after #%0d (%s): pc=%h, expected %h", tag, idx,
                     op.name(), dut.pc, model_pc);
        end
        for (int r = 1; r < 32; r++) begin
            checks++;
            if (dut_reg(r) !== model_regs[r]) begin
                errors++;
                $display("FAIL %s after #%0d (%s): x%0d=%h, expected %h", tag,
                         idx, op.name(), r, dut_reg(r), model_regs[r]);
            end
        end
    endtask

    task automatic compare_dmem(input string tag);
        logic [31:0] w;
        int bad;
        bad = 0;
        for (int i = 0; i < DMEM_WORDS; i++) begin
            w = {model_mem[4*i+3], model_mem[4*i+2], model_mem[4*i+1],
                 model_mem[4*i]};
            checks++;
            if (dm.mem[i] !== w) begin
                errors++;
                if (bad++ < 8)
                    $display("FAIL %s dmem[%h]=%h, expected %h", tag, 4*i,
                             dm.mem[i], w);
            end
        end
    endtask

    // Fill data memory (RTL and model) with random words, or zeros.
    task automatic init_dmem(input bit random_fill);
        logic [31:0] w;
        for (int i = 0; i < DMEM_WORDS; i++) begin
            w = random_fill ? $urandom(seed) : 32'd0;
            dm.mem[i] = w;
            {model_mem[4*i+3], model_mem[4*i+2], model_mem[4*i+1],
             model_mem[4*i]} = w;
        end
    endtask

    // Reset the core, then run until the model halts or its PC leaves the
    // program, comparing architectural state after every cycle. After a
    // halt, run a few more cycles to check that the core stays parked
    // (same pc, no register or memory writes, halt still high).
    task automatic run_program(input string tag, input bit must_halt = 1'b0);
        int cycles, idx;
        for (int r = 0; r < 32; r++) model_regs[r] = 32'd0;
        model_pc = 32'd0;
        model_halted = 1'b0;
        rst = 1;
        @(posedge clk); @(posedge clk);
        @(negedge clk) rst = 0;
        compare_state(tag, 0);
        cycles = 0;
        idx = 0;
        while (!model_halted && model_pc < 4 * p_len && cycles < MAX_CYCLES) begin
            idx = model_pc / 4;
            @(posedge clk);
            model_exec(p_op[idx], p_rd[idx], p_rs1[idx], p_rs2[idx], p_imm[idx]);
            @(negedge clk);
            compare_state(tag, idx);
            cycles++;
        end
        if (model_halted)
            repeat (3) begin
                @(negedge clk);
                compare_state({tag, " (parked)"}, idx);
            end
        checks++;
        if (cycles >= MAX_CYCLES) begin
            errors++;
            $display("FAIL %s: still running after %0d cycles", tag, cycles);
        end
        checks++;
        if (must_halt && !model_halted) begin
            errors++;
            $display("FAIL %s: program ended without halting", tag);
        end
        compare_dmem(tag);
    endtask

    task automatic clear_imem();
        for (int i = 0; i < IMEM_WORDS; i++) begin
            im.mem[i] = 32'd0;
            no_land[i] = 1'b0;
        end
        p_len = 0;
    endtask

    task automatic expect_reg(input string tag, input int r, input logic [31:0] v);
        checks++;
        if (dut_reg(r) !== v) begin
            errors++;
            $display("FAIL %s: x%0d=%h, expected %h", tag, r, dut_reg(r), v);
        end
    endtask

    task automatic expect_word(input string tag, input int addr,
                               input logic [31:0] v);
        checks++;
        if (dm.mem[addr / 4] !== v) begin
            errors++;
            $display("FAIL %s: dmem[%h]=%h, expected %h", tag, addr,
                     dm.mem[addr / 4], v);
        end
    endtask

    // ---- random program generation -----------------------------------------
    function automatic int rand_range(input int lo, input int hi);
        return lo + int'($urandom(seed) % (hi - lo + 1));
    endfunction

    // Any register except the reserved ones (x0 included).
    function automatic int rand_dest();
        return rand_range(0, LOOP_REG - 1);
    endfunction

    // Base pointers: 0x400, 0x1000, 0x2000, 0x3800. With offsets in
    // [-1024, 1023] every access stays inside the 16 KiB data memory.
    task automatic emit_bases();
        emit(ADDI, 28, 0, 0, 12'h100); emit(SLLI, 28, 28, 0, 2);
        emit(ADDI, 29, 0, 0, 12'h200); emit(SLLI, 29, 29, 0, 3);
        emit(ADDI, 30, 0, 0, 12'h400); emit(SLLI, 30, 30, 0, 3);
        emit(ADDI, 31, 0, 0, 12'h700); emit(SLLI, 31, 31, 0, 3);
    endtask

    // A naturally aligned offset for an access of `size` bytes. Half the
    // time it is small (+-64) so loads often hit recently stored bytes.
    function automatic int rand_offset(input int size);
        int off;
        off = ($urandom(seed) % 2) ? rand_range(-64, 63) : rand_range(-1024, 1023);
        return off & ~(size - 1);
    endfunction

    function automatic int access_size(input op_t op);
        case (op)
            LB, LBU, SB: return 1;
            LH, LHU, SH: return 2;
            default:     return 4;
        endcase
    endfunction

    // Largest forward skip (in instructions) for a control transfer emitted
    // next: at most 8, and never past the end of the program.
    function automatic int max_skip(input int len);
        return (len - p_len < 8) ? len - p_len : 8;
    endfunction

    // One random straight-line instruction: ALU op, LUI/AUIPC, FENCE, load
    // or store.
    task automatic emit_straight();
        op_t op;
        int  kind, base, sub;
        kind = $urandom(seed) % 4;
        base = FIRST_BASE + int'($urandom(seed) % 4);
        sub  = $urandom(seed) % 16;
        if (kind < 2 && sub < 2) begin
            emit(($urandom(seed) % 2) ? LUI : AUIPC, rand_dest(), 0, 0,
                 $urandom(seed));
        end else if (kind < 2 && sub == 2) begin
            emit(FENCE, 0, 0, 0, 0);
        end else if (kind < 2) begin
            op = op_t'(FIRST_ALU + int'($urandom(seed) % NUM_ALU));
            emit(op, rand_dest(), rand_range(0, 31), rand_range(0, 31),
                 $urandom(seed));
        end else if (kind == 2) begin
            op = op_t'(FIRST_LD + int'($urandom(seed) % NUM_LD));
            emit(op, rand_dest(), base, 0, rand_offset(access_size(op)));
        end else begin
            op = op_t'(FIRST_ST + int'($urandom(seed) % NUM_ST));
            emit(op, 0, base, rand_range(0, 31), rand_offset(access_size(op)));
        end
    endtask

    // Random program body up to `len` instructions. Control flow is kept
    // terminating by construction:
    //   - random branches only jump forward (1..8 instructions, never past
    //     the end), with rs2 == rs1 one time in eight so beq/bge/bgeu are
    //     taken often;
    //   - JAL jumps forward the same way, linking into a random register;
    //   - JALR comes as a pair "jal rL, +4 ; jalr rd, rL, 4k(+1)" so rL holds
    //     the JALR's own address and the target is 1..8 instructions ahead
    //     (an odd offset checks that bit 0 is cleared);
    //   - backward branches only appear as countdown loops
    //       addi x27, x0, n ; body ; addi x27, x27, -1 ; blt x0, x27, body
    //     whose bodies are straight-line. x27 is positive only right after
    //     the loop's own addi, so a forward branch landing inside a body
    //     leaves the loop after at most n iterations.
    task automatic emit_random(input int len);
        op_t op;
        int  kind, rs1, rs2, body, start, link;
        while (p_len < len) begin
            kind = $urandom(seed) % 32;
            if (kind < 24 || len - p_len < 4) begin
                emit_straight();
            end else if (kind < 28) begin
                op  = op_t'(FIRST_BR + int'($urandom(seed) % NUM_BR));
                rs1 = rand_range(0, 31);
                rs2 = ($urandom(seed) % 8 == 0) ? rs1 : rand_range(0, 31);
                emit(op, 0, rs1, rs2, 4 * rand_range(1, max_skip(len)));
            end else if (kind == 28) begin
                emit(JAL, rand_dest(), 0, 0, 4 * rand_range(1, max_skip(len)));
            end else if (kind == 29) begin
                link = rand_range(1, LOOP_REG - 1);
                emit(JAL, link, 0, 0, 4);
                no_land[p_len] = 1'b1;
                emit(JALR, rand_dest(), link, 0,
                     4 * rand_range(1, max_skip(len)) + rand_range(0, 1));
            end else begin
                body = rand_range(1, (len - p_len - 3 < 6) ? len - p_len - 3 : 6);
                emit(ADDI, LOOP_REG, 0, 0, rand_range(1, 6));
                start = p_len;
                repeat (body) emit_straight();
                emit(ADDI, LOOP_REG, LOOP_REG, 0, -1);
                emit(BLT, 0, 0, LOOP_REG, 4 * (start - p_len));
            end
        end
        // A forward transfer landing on a pair's JALR would skip the JAL
        // that sets its base, and a stale base can point backwards (an
        // endless loop). Retarget it to the JAL, which is still ahead of it.
        // This covers branches, JAL and the pairs' own JALRs (whose base is
        // their own address, so the target is also k + imm/4). Offset 4
        // onto a JALR can only be the pair's own JAL, which is left alone.
        for (int k = 0; k < p_len; k++) begin
            op_t o;
            int  off, tgt;
            o   = op_t'(p_op[k]);
            off = int'($signed(p_imm[k]));
            if ((o >= FIRST_BR && o < FIRST_BR + NUM_BR) || o == JAL ||
                    (o == JALR && no_land[k])) begin
                tgt = k + off / 4;
                if (off > 4 && tgt < p_len && no_land[tgt])
                    set_imm(k, off - 4);
            end
        end
    endtask

    // One branch whose taken/not-taken outcome is visible in a register:
    // if taken it skips "addi marker, x0, 1", so marker stays 0.
    task automatic emit_br_case(input op_t op, input int rs1, input int rs2,
                                input int marker);
        emit(op, 0, rs1, rs2, 8);
        emit(ADDI, marker, 0, 0, 1);
    endtask

    initial begin
        #1;     // let the memories' own initial blocks finish
        if ($value$plusargs("seed=%d", seed))
            $display("tb_core_sc: random seed %0d", seed);

        // ---- 1. directed ALU program, expected values worked out by hand --
        clear_imem();
        init_dmem(0);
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
        run_program("alu");
        expect_reg("alu", 1, 32'd5);          expect_reg("alu", 2, 32'd10);
        expect_reg("alu", 3, 32'd15);         expect_reg("alu", 4, 32'd10);
        expect_reg("alu", 5, 32'hFFFF_FFFF);  expect_reg("alu", 6, 32'h0000_000F);
        expect_reg("alu", 7, 32'hFFFF_FFFF);  expect_reg("alu", 8, 32'h8000_0000);
        expect_reg("alu", 9, 32'hFFE0_0000);  expect_reg("alu", 10, 32'd1);
        expect_reg("alu", 11, 32'd0);         expect_reg("alu", 12, 32'd1);
        expect_reg("alu", 13, 32'hFFFF_FFF0); expect_reg("alu", 14, 32'h0000_00F0);
        expect_reg("alu", 15, 32'h0000_00FF); expect_reg("alu", 16, 32'd0);
        expect_reg("alu", 17, 32'd5);

        // ---- 2. directed load/store program ------------------------------
        clear_imem();
        init_dmem(0);
        emit(ADDI, 1, 0, 0, 12'h100);     // x1 = 0x100 (base)
        emit(ADDI, 2, 0, 0, -2);          // x2 = 0xfffffffe
        emit(SW,   0, 1, 2, 0);           // [0x100] = fe ff ff ff
        emit(ADDI, 3, 0, 0, 12'h07f);     // x3 = 0x7f
        emit(SB,   0, 1, 3, 4);           // [0x104] = 7f
        emit(ADDI, 4, 0, 0, 12'h080);     // x4 = 0x80
        emit(SB,   0, 1, 4, 5);           // [0x105] = 80
        emit(SH,   0, 1, 2, 6);           // [0x106] = fe ff
        emit(LW,   5, 1, 0, 4);           // x5  = 0xfffe807f
        emit(LB,   6, 1, 0, 5);           // x6  = 0xffffff80
        emit(LBU,  7, 1, 0, 5);           // x7  = 0x00000080
        emit(LH,   8, 1, 0, 6);           // x8  = 0xfffffffe
        emit(LHU,  9, 1, 0, 6);           // x9  = 0x0000fffe
        emit(LH,  10, 1, 0, 4);           // x10 = 0xffff807f
        emit(LB,  11, 1, 0, 4);           // x11 = 0x0000007f (positive byte)
        emit(SW,   0, 1, 3, -4);          // [0x0fc] = 0x7f (negative offset)
        emit(LW,  12, 1, 0, -4);          // x12 = 0x0000007f
        emit(LB,   0, 1, 0, 0);           // load into x0 is discarded
        emit(LW,  13, 1, 0, 0);           // x13 = 0xfffffffe
        emit(ADDI,13, 13, 0, 1);          // load result used next cycle
        emit(SB,   0, 1, 2, 3);           // [0x103] = fe
        emit(LW,  14, 1, 0, 0);           // x14 = 0xfefffffe
        emit(SH,   0, 1, 3, 2);           // [0x102] = 7f 00
        emit(LW,  15, 1, 0, 0);           // x15 = 0x007ffffe
        emit(LW,   1, 1, 0, 4);           // rd == rs1: x1 = 0xfffe807f
        run_program("ldst");
        expect_reg("ldst", 5,  32'hFFFE_807F); expect_reg("ldst", 6,  32'hFFFF_FF80);
        expect_reg("ldst", 7,  32'h0000_0080); expect_reg("ldst", 8,  32'hFFFF_FFFE);
        expect_reg("ldst", 9,  32'h0000_FFFE); expect_reg("ldst", 10, 32'hFFFF_807F);
        expect_reg("ldst", 11, 32'h0000_007F); expect_reg("ldst", 12, 32'h0000_007F);
        expect_reg("ldst", 13, 32'hFFFF_FFFF); expect_reg("ldst", 14, 32'hFEFF_FFFE);
        expect_reg("ldst", 15, 32'h007F_FFFE); expect_reg("ldst", 1,  32'hFFFE_807F);
        expect_word("ldst", 32'h0fc, 32'h0000_007F);
        expect_word("ldst", 32'h100, 32'h007F_FFFE);
        expect_word("ldst", 32'h104, 32'hFFFE_807F);

        // ---- 3. directed branch program -----------------------------------
        begin
            int f0, b, e0, t, bb, fin;
            clear_imem();
            init_dmem(0);
            emit(ADDI, 1, 0, 0, -1);          // x1 = -1 (0xffffffff)
            emit(ADDI, 2, 0, 0, 1);           // x2 = 1
            emit_br_case(BEQ,  1, 1, 3);      // taken
            emit_br_case(BEQ,  1, 2, 4);      // not taken
            emit_br_case(BNE,  1, 2, 5);      // taken
            emit_br_case(BNE,  2, 2, 6);      // not taken
            emit_br_case(BLT,  1, 2, 7);      // -1 < 1: taken
            emit_br_case(BLT,  2, 1, 8);      // not taken
            emit_br_case(BGE,  2, 1, 9);      // 1 >= -1: taken
            emit_br_case(BGE,  1, 1, 10);     // equal: taken
            emit_br_case(BLTU, 1, 2, 11);     // 0xffffffff <u 1: not taken
            emit_br_case(BLTU, 2, 1, 12);     // taken
            emit_br_case(BGEU, 1, 2, 13);     // taken
            emit_br_case(BGEU, 2, 1, 14);     // not taken
            emit_br_case(BLT,  1, 1, 15);     // equal: not taken
            emit_br_case(BGEU, 0, 0, 20);     // x0 >= x0: taken
            // Loop: x16 = 10 + 9 + ... + 1 = 55 (backward branch).
            emit(ADDI, 16, 0, 0, 0);
            emit(ADDI, 17, 0, 0, 10);
            emit(ADD,  16, 16, 17, 0);
            emit(ADDI, 17, 17, 0, -1);
            emit(BNE,  0, 17, 0, -8);
            // Far branches (offsets > 2 KiB use imm[11] and imm[12]):
            //   f0: jump forward over 600 instructions to t
            //   t:  blt x0, x19 jumps far back to b
            //   b:  count the visit, then jump forward to fin
            f0 = p_len; emit(BEQ, 0, 0, 0, 0);          // -> t (patched)
            b  = p_len; emit(ADDI, 21, 21, 0, 1);
            e0 = p_len; emit(BEQ, 0, 0, 0, 0);          // -> fin (patched)
            repeat (600) emit(ADDI, 18, 18, 0, 1);      // never executed
            t  = p_len; emit(ADDI, 19, 0, 0, 7);
            bb = p_len; emit(BLT, 0, 0, 19, 4 * (b - bb));
            fin = p_len; emit(ADDI, 22, 0, 0, 9);
            set_imm(f0, 4 * (t - f0));
            set_imm(e0, 4 * (fin - e0));
            run_program("branch");
            for (int r = 3; r <= 15; r++)
                expect_reg("branch", r,
                           (r == 4 || r == 6 || r == 8 || r == 11 ||
                            r == 14 || r == 15) ? 32'd1 : 32'd0);
            expect_reg("branch", 16, 32'd55); expect_reg("branch", 17, 32'd0);
            expect_reg("branch", 18, 32'd0);  expect_reg("branch", 19, 32'd7);
            expect_reg("branch", 20, 32'd0);  expect_reg("branch", 21, 32'd1);
            expect_reg("branch", 22, 32'd9);
            checks++;
            if (dut.pc !== 4 * p_len) begin
                errors++;
                $display("FAIL branch: pc=%h, expected %h", dut.pc, 4 * p_len);
            end
        end

        // ---- 4. directed jump program ---------------------------------------
        begin
            int call, ret_to, j_end, f, l2, a5, odd, t, a8, self, u, b, e0,
                far, fin;
            clear_imem();
            init_dmem(0);
            // Function call and return.
            emit(ADDI, 10, 0, 0, 5);                 // x10 = 5 (argument)
            call = p_len;   emit(JAL, 1, 0, 0, 0);   // call f, x1 = return
            ret_to = p_len; emit(ADDI, 11, 10, 0, 0); // x11 = f(5) = 10
            j_end = p_len;  emit(JAL, 0, 0, 0, 0);   // jump over f, no link
            f = p_len;      emit(ADD, 10, 10, 10, 0); // f: x10 += x10
                            emit(JALR, 0, 1, 0, 0);  //    return
            // JALR with an odd offset: target bit 0 must be cleared.
            l2 = p_len;
            a5 = p_len;     emit(ADDI, 5, 0, 0, 0);  // x5 = 4*t - 1 (patched)
            odd = p_len;    emit(JALR, 6, 5, 0, 2);  // -> (4t + 1) & ~1 = 4t
                            emit(ADDI, 7, 0, 0, 1);  // skipped
            // JALR with rd == rs1: the target uses the old x8.
            t = p_len;
            a8 = p_len;     emit(ADDI, 8, 0, 0, 0);  // x8 = 4*u (patched)
            self = p_len;   emit(JALR, 8, 8, 0, 0);  // -> u, x8 = link
                            emit(ADDI, 9, 0, 0, 1);  // skipped
            // Far jumps (> 2 KiB) forward and backward.
            u = p_len;      emit(JAL, 12, 0, 0, 0);  // -> far (patched)
            b = p_len;      emit(ADDI, 13, 13, 0, 1); // reached from far
            e0 = p_len;     emit(JAL, 0, 0, 0, 0);   // -> fin (patched)
            repeat (600)    emit(ADDI, 14, 14, 0, 1); // never executed
            far = p_len;    emit(JAL, 15, 0, 0, 4 * (b - p_len));
            fin = p_len;    emit(ADDI, 16, 0, 0, 3);
            set_imm(call,  4 * (f - call));
            set_imm(j_end, 4 * (l2 - j_end));
            set_imm(a5,    4 * t - 1);
            set_imm(a8,    4 * u);
            set_imm(u,     4 * (far - u));
            set_imm(e0,    4 * (fin - e0));
            run_program("jump");
            expect_reg("jump", 1,  4 * call + 4);
            expect_reg("jump", 10, 32'd10);     expect_reg("jump", 11, 32'd10);
            expect_reg("jump", 6,  4 * odd + 4); expect_reg("jump", 7, 32'd0);
            expect_reg("jump", 8,  4 * self + 4); expect_reg("jump", 9, 32'd0);
            expect_reg("jump", 12, 4 * u + 4);  expect_reg("jump", 13, 32'd1);
            expect_reg("jump", 14, 32'd0);      expect_reg("jump", 15, 4 * far + 4);
            expect_reg("jump", 16, 32'd3);
            checks++;
            if (dut.pc !== 4 * p_len) begin
                errors++;
                $display("FAIL jump: pc=%h, expected %h", dut.pc, 4 * p_len);
            end
        end

        // ---- 5. directed LUI/AUIPC program ----------------------------------
        begin
            int ap, jr;
            clear_imem();
            init_dmem(0);
            emit(LUI,   1, 0, 0, 32'h1234_5000);   // x1 = 0x12345000
            emit(ADDI,  1, 1, 0, 12'h678);         // x1 = 0x12345678
            emit(LUI,   2, 0, 0, 32'hFFFF_F000);   // all-ones upper bits
            emit(LUI,   3, 0, 0, 32'h8000_0000);   // only bit 31
            emit(AUIPC, 4, 0, 0, 32'h0);           // x4 = pc = 0x10
            emit(AUIPC, 5, 0, 0, 32'h0000_1000);   // x5 = 0x14 + 0x1000
            emit(AUIPC, 6, 0, 0, 32'hFFFF_F000);   // x6 = 0x18 - 0x1000
            emit(LUI,   0, 0, 0, 32'hABCD_E000);   // write to x0 ignored
            // lui + addi with a negative low part needs the +1 upper fix-up.
            emit(LUI,   7, 0, 0, 32'h1234_6000);
            emit(ADDI,  7, 7, 0, -1928);           // -0x788: x7 = 0x12345878
            emit(LUI,   8, 0, 0, 32'hFFFF_F000);
            emit(LUI,   8, 0, 0, 32'h0000_1000);   // overwrite, no merging
            // auipc + jalr: pc-relative jump over one instruction.
            ap = p_len; emit(AUIPC, 9, 0, 0, 32'h0);
            jr = p_len; emit(JALR, 10, 9, 0, 12);  // -> ap + 12
                        emit(ADDI, 11, 0, 0, 1);   // skipped
                        emit(ADDI, 12, 0, 0, 2);
            run_program("lui_auipc");
            expect_reg("lui_auipc", 1,  32'h1234_5678);
            expect_reg("lui_auipc", 2,  32'hFFFF_F000);
            expect_reg("lui_auipc", 3,  32'h8000_0000);
            expect_reg("lui_auipc", 4,  32'h0000_0010);
            expect_reg("lui_auipc", 5,  32'h0000_1014);
            expect_reg("lui_auipc", 6,  32'hFFFF_F018);
            expect_reg("lui_auipc", 7,  32'h1234_5878);
            expect_reg("lui_auipc", 8,  32'h0000_1000);
            expect_reg("lui_auipc", 9,  4 * ap);
            expect_reg("lui_auipc", 10, 4 * jr + 4);
            expect_reg("lui_auipc", 11, 32'd0);
            expect_reg("lui_auipc", 12, 32'd2);
        end

        // ---- 6. directed halt programs --------------------------------------
        // ECALL after straight-line code with a FENCE in the middle: the
        // instructions after the ECALL (a register write and a store) must
        // never take effect.
        clear_imem();
        init_dmem(0);
        emit(ADDI,  1, 0, 0, 7);              // x1 = 7
        emit(FENCE, 0, 0, 0, 0);              // no-op
        emit(ADDI,  2, 1, 0, 1);              // x2 = 8
        emit(SW,    0, 0, 1, 12'h40);         // [0x40] = 7
        emit(ECALL, 0, 0, 0, 0);              // halt at pc 0x10
        emit(ADDI,  3, 0, 0, 3);              // never executed
        emit(SW,    0, 0, 2, 12'h40);         // never executed
        run_program("ecall", 1'b1);
        expect_reg("ecall", 1, 32'd7); expect_reg("ecall", 2, 32'd8);
        expect_reg("ecall", 3, 32'd0);
        expect_word("ecall", 32'h40, 32'd7);
        checks++;
        if (dut.pc !== 32'h10 || halt !== 1'b1) begin
            errors++;
            $display("FAIL ecall: pc=%h halt=%b, expected 00000010 1", dut.pc, halt);
        end

        // EBREAK reached by a taken branch, past a skipped instruction.
        clear_imem();
        init_dmem(0);
        emit(ADDI,   1, 0, 0, 5);
        emit(BEQ,    0, 0, 0, 8);             // -> ebreak
        emit(ADDI,   2, 0, 0, 1);             // skipped
        emit(EBREAK, 0, 0, 0, 0);             // halt at pc 0xc
        emit(ADDI,   4, 0, 0, 1);             // never executed
        run_program("ebreak", 1'b1);
        expect_reg("ebreak", 1, 32'd5); expect_reg("ebreak", 2, 32'd0);
        expect_reg("ebreak", 4, 32'd0);
        checks++;
        if (dut.pc !== 32'h0c || halt !== 1'b1) begin
            errors++;
            $display("FAIL ebreak: pc=%h halt=%b, expected 0000000c 1", dut.pc, halt);
        end

        // ---- 7. random programs ----------------------------------------------
        // Each ends with an ECALL, so every random run finishes by halting.
        for (int prog = 0; prog < 8; prog++) begin
            clear_imem();
            init_dmem(1);
            emit_bases();
            // Seed the general registers so later ops see varied values.
            for (int r = 1; r < LOOP_REG; r++)
                emit(ADDI, r, 0, 0, $urandom(seed));
            emit_random(IMEM_WORDS - 2);
            emit(ECALL, 0, 0, 0, 0);
            run_program($sformatf("random%0d", prog), 1'b1);
        end

        if (errors == 0)
            $display("PASS tb_core_sc (%0d checks; branches: %0d taken, %0d not taken; %0d jumps; %0d halts)",
                     checks, n_taken, n_not_taken, n_jumps, n_halts);
        else
            $fatal(1, "tb_core_sc: %0d errors", errors);
        $finish;
    end
endmodule
