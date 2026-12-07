// Self-checking immediate generator testbench.
// The reference model goes the other way: it *encodes* a known immediate into
// the instruction bits (as laid out in the ISA spec) with all other bits
// random, then checks that the DUT decodes the same value back. Walking-one
// immediates catch any swapped or misplaced bit; real encodings from the
// assembler catch a shared misunderstanding of the layout.
`include "rv32i_defs.svh"

module tb_immgen;
    logic [31:0] instr, imm;
    logic [2:0]  sel;
    int          errors = 0;
    int          checks = 0;
    int          seed   = 32'h1D1E_5EED;

    immgen dut (.instr(instr), .sel(sel), .imm(imm));

    function automatic string fmt_name(input logic [2:0] f);
        case (f)
            `IMM_I: return "I";
            `IMM_S: return "S";
            `IMM_B: return "B";
            `IMM_U: return "U";
            `IMM_J: return "J";
            default: return "?";
        endcase
    endfunction

    // Width of the encodable immediate per format, and which low bits are
    // implicitly zero.
    function automatic int imm_bits(input logic [2:0] f);
        case (f)
            `IMM_I, `IMM_S: return 12;
            `IMM_B:         return 13;
            `IMM_J:         return 21;
            default:        return 32;   // U
        endcase
    endfunction

    function automatic logic [31:0] legalize(input logic [2:0] f,
                                             input logic [31:0] raw);
        logic [31:0] v;
        int n;
        n = imm_bits(f);
        // Sign-extend from bit n-1.
        v = raw;
        for (int i = n; i < 32; i++) v[i] = raw[n-1];
        if (f == `IMM_B || f == `IMM_J) v[0] = 1'b0;
        if (f == `IMM_U) v[11:0] = 12'd0;
        return v;
    endfunction

    // Place imm into the instruction fields of format f; other bits of
    // `base` are kept as they are.
    function automatic logic [31:0] encode(input logic [2:0] f,
                                           input logic [31:0] v,
                                           input logic [31:0] base);
        logic [31:0] w;
        w = base;
        case (f)
            `IMM_I: w[31:20] = v[11:0];
            `IMM_S: begin w[31:25] = v[11:5]; w[11:7] = v[4:0]; end
            `IMM_B: begin
                w[31] = v[12]; w[30:25] = v[10:5];
                w[11:8] = v[4:1]; w[7] = v[11];
            end
            `IMM_U: w[31:12] = v[31:12];
            `IMM_J: begin
                w[31] = v[20]; w[30:21] = v[10:1];
                w[20] = v[11]; w[19:12] = v[19:12];
            end
            default: ;
        endcase
        return w;
    endfunction

    task automatic check(input string name, input logic [2:0] f,
                         input logic [31:0] ins, input logic [31:0] exp);
        instr = ins; sel = f;
        #1;
        checks++;
        if (imm !== exp) begin
            errors++;
            $display("FAIL %s [%s] instr=%h: got %h, expected %h",
                     name, fmt_name(f), ins, imm, exp);
        end
    endtask

    task automatic roundtrip(input string name, input logic [2:0] f,
                             input logic [31:0] raw);
        logic [31:0] v;
        v = legalize(f, raw);
        check(name, f, encode(f, v, $urandom(seed)), v);
    endtask

    logic [2:0] fmts [0:4];

    initial begin
        fmts[0] = `IMM_I; fmts[1] = `IMM_S; fmts[2] = `IMM_B;
        fmts[3] = `IMM_U; fmts[4] = `IMM_J;

        // Real encodings (from the GNU assembler).
        check("addi x1,x0,-1",     `IMM_I, 32'hFFF0_0093, 32'hFFFF_FFFF);
        check("addi x1,x0,2047",   `IMM_I, 32'h7FF0_0093, 32'h0000_07FF);
        check("lw x5,-2048(x2)",   `IMM_I, 32'h8001_2283, 32'hFFFF_F800);
        check("sw x2,8(x1)",       `IMM_S, 32'h0020_A423, 32'h0000_0008);
        check("sw x2,-4(x1)",      `IMM_S, 32'hFE20_AE23, 32'hFFFF_FFFC);
        check("beq x0,x0,-4",      `IMM_B, 32'hFE00_0EE3, 32'hFFFF_FFFC);
        check("bne x1,x2,+2048",   `IMM_B, 32'h0020_90E3, 32'h0000_0800);
        check("lui x5,0x12345",    `IMM_U, 32'h1234_52B7, 32'h1234_5000);
        check("auipc x1,0xfffff",  `IMM_U, 32'hFFFF_F097, 32'hFFFF_F000);
        check("jal x1,+2048",      `IMM_J, 32'h0010_00EF, 32'h0000_0800);
        check("jal x0,-8",         `IMM_J, 32'hFF9F_F06F, 32'hFFFF_FFF8);

        foreach (fmts[k]) begin
            // Edge values: 0, -1, most positive, most negative.
            roundtrip("zero", fmts[k], 32'd0);
            roundtrip("minus one", fmts[k], 32'hFFFF_FFFF);
            roundtrip("max", fmts[k], 32'h7FFF_FFFF >> (32 - imm_bits(fmts[k])));
            roundtrip("min", fmts[k], 32'd1 << (imm_bits(fmts[k]) - 1));
            // Walking one through every bit position.
            for (int b = 0; b < 32; b++)
                roundtrip($sformatf("walk bit %0d", b), fmts[k], 32'd1 << b);
            // Random immediates with random surrounding bits.
            repeat (2000) roundtrip("random", fmts[k], $urandom(seed));
        end

        // Unused select codes produce zero.
        for (int s = 5; s < 8; s++)
            check("unused sel", 3'(s), 32'hFFFF_FFFF, 32'd0);

        if (errors == 0)
            $display("PASS tb_immgen (%0d checks)", checks);
        else
            $fatal(1, "tb_immgen: %0d errors", errors);
        $finish;
    end
endmodule
