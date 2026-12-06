// Self-checking ALU testbench: directed corner cases + random vectors
// compared against a behavioral reference model.
`include "rv32i_defs.svh"

module tb_alu;
    localparam int NOPS = 10;

    logic [3:0]  op;
    logic [31:0] a, b, y;
    logic        zero;
    int          errors = 0;
    int          checks = 0;
    int          seed   = 32'h00C0FFEE;

    alu dut (.op(op), .a(a), .b(b), .y(y), .zero(zero));

    // Reference model. Shifts and compares are written differently from
    // the RTL (bit loops / sign-bit logic) so a shared mistake is unlikely.
    function automatic logic [31:0] model(input logic [3:0] o,
                                          input logic [31:0] x,
                                          input logic [31:0] z);
        logic [31:0] r;
        int sh;
        sh = z[4:0];
        case (o)
            `ALU_ADD: return x + z;
            `ALU_SUB: return x - z;
            `ALU_AND: return x & z;
            `ALU_OR:  return x | z;
            `ALU_XOR: return x ^ z;
            `ALU_SLL: begin
                for (int i = 0; i < 32; i++) r[i] = (i >= sh) ? x[i - sh] : 1'b0;
                return r;
            end
            `ALU_SRL: begin
                for (int i = 0; i < 32; i++) r[i] = (i + sh < 32) ? x[i + sh] : 1'b0;
                return r;
            end
            `ALU_SRA: begin
                for (int i = 0; i < 32; i++) r[i] = (i + sh < 32) ? x[i + sh] : x[31];
                return r;
            end
            `ALU_SLT:
                // Different signs: the negative one is smaller.
                return (x[31] != z[31]) ? {31'd0, x[31]} : {31'd0, x < z};
            `ALU_SLTU: return {31'd0, x < z};
            default:  return 32'd0;
        endcase
    endfunction

    task automatic check(input logic [3:0] o, input logic [31:0] x,
                         input logic [31:0] z);
        logic [31:0] exp;
        op = o; a = x; b = z;
        #1;
        exp = model(o, x, z);
        checks++;
        if (y !== exp || zero !== (exp == 32'd0)) begin
            errors++;
            $display("FAIL op=%0d a=%h b=%h : y=%h zero=%b, expected %h",
                     o, x, z, y, zero, exp);
        end
    endtask

    // Directed check with a hand-computed expected value.
    task automatic expect_eq(input string name, input logic [3:0] o,
                             input logic [31:0] x, input logic [31:0] z,
                             input logic [31:0] exp);
        op = o; a = x; b = z;
        #1;
        checks++;
        if (y !== exp || zero !== (exp == 32'd0)) begin
            errors++;
            $display("FAIL %s: y=%h zero=%b, expected %h", name, y, zero, exp);
        end
    endtask

    logic [31:0] EDGES[8];

    initial begin
        // (Icarus cannot assign whole unpacked arrays, so fill element-wise.)
        EDGES[0] = 32'h0000_0000; EDGES[1] = 32'h0000_0001;
        EDGES[2] = 32'h7FFF_FFFF; EDGES[3] = 32'h8000_0000;
        EDGES[4] = 32'hFFFF_FFFF; EDGES[5] = 32'hA5A5_5A5A;
        EDGES[6] = 32'h0000_001F; EDGES[7] = 32'h0000_0020;

        // Hand-picked results, independent of the reference model.
        expect_eq("add wraparound", `ALU_ADD, 32'hFFFF_FFFF, 32'd1, 32'd0);
        expect_eq("sub underflow",  `ALU_SUB, 32'd0, 32'd1, 32'hFFFF_FFFF);
        expect_eq("sub equal",      `ALU_SUB, 32'd1234, 32'd1234, 32'd0);
        expect_eq("sll 4",          `ALU_SLL, 32'h0000_00F1, 32'd4, 32'h0000_0F10);
        expect_eq("sll 31",         `ALU_SLL, 32'd1, 32'd31, 32'h8000_0000);
        expect_eq("sll uses b[4:0]",`ALU_SLL, 32'd1, 32'd33, 32'd2);
        expect_eq("srl msb",        `ALU_SRL, 32'h8000_0000, 32'd31, 32'd1);
        expect_eq("srl no sign",    `ALU_SRL, 32'hF000_0000, 32'd4, 32'h0F00_0000);
        expect_eq("sra sign fill",  `ALU_SRA, 32'hF000_0000, 32'd4, 32'hFF00_0000);
        expect_eq("sra positive",   `ALU_SRA, 32'h7000_0000, 32'd4, 32'h0700_0000);
        expect_eq("sra -1 by 31",   `ALU_SRA, 32'hFFFF_FFFF, 32'd31, 32'hFFFF_FFFF);
        expect_eq("sra shift 0",    `ALU_SRA, 32'h8000_0001, 32'd32, 32'h8000_0001);
        expect_eq("slt -1 < 1",     `ALU_SLT, 32'hFFFF_FFFF, 32'd1, 32'd1);
        expect_eq("slt 1 < -1",     `ALU_SLT, 32'd1, 32'hFFFF_FFFF, 32'd0);
        expect_eq("slt min < max",  `ALU_SLT, 32'h8000_0000, 32'h7FFF_FFFF, 32'd1);
        expect_eq("slt equal",      `ALU_SLT, 32'd5, 32'd5, 32'd0);
        expect_eq("sltu 1 < -1",    `ALU_SLTU, 32'd1, 32'hFFFF_FFFF, 32'd1);
        expect_eq("sltu -1 < 1",    `ALU_SLTU, 32'hFFFF_FFFF, 32'd1, 32'd0);
        expect_eq("sltu 0 < 1",     `ALU_SLTU, 32'd0, 32'd1, 32'd1);

        // Every op against every pair of edge values.
        for (int o = 0; o < NOPS; o++)
            foreach (EDGES[j])
                foreach (EDGES[k])
                    check(o[3:0], EDGES[j], EDGES[k]);

        // Seeded random vectors, so any failure is reproducible.
        repeat (5000)
            check($urandom(seed) % NOPS, $urandom(seed), $urandom(seed));

        if (errors == 0)
            $display("PASS tb_alu (%0d checks)", checks);
        else
            $fatal(1, "tb_alu: %0d errors", errors);
        $finish;
    end
endmodule
