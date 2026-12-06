// Self-checking ALU testbench: directed corner cases + random vectors
// compared against a behavioral reference model.
`include "rv32i_defs.svh"

module tb_alu;
    logic [3:0]  op;
    logic [31:0] a, b, y;
    logic        zero;
    int          errors = 0;
    int          checks = 0;
    int          seed   = 32'h00C0FFEE;

    alu dut (.op(op), .a(a), .b(b), .y(y), .zero(zero));

    function automatic logic [31:0] model(input logic [3:0] o,
                                          input logic [31:0] x,
                                          input logic [31:0] z);
        case (o)
            `ALU_ADD: return x + z;
            `ALU_SUB: return x - z;
            `ALU_AND: return x & z;
            `ALU_OR:  return x | z;
            `ALU_XOR: return x ^ z;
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

    logic [3:0]  OPS[5];
    logic [31:0] EDGES[6];

    initial begin
        // (Icarus cannot assign whole unpacked arrays, so fill element-wise.)
        OPS[0] = `ALU_ADD; OPS[1] = `ALU_SUB; OPS[2] = `ALU_AND;
        OPS[3] = `ALU_OR;  OPS[4] = `ALU_XOR;
        EDGES[0] = 32'h0000_0000; EDGES[1] = 32'h0000_0001;
        EDGES[2] = 32'h7FFF_FFFF; EDGES[3] = 32'h8000_0000;
        EDGES[4] = 32'hFFFF_FFFF; EDGES[5] = 32'hA5A5_5A5A;

        // Hand-picked results, independent of the reference model.
        op = `ALU_ADD; a = 32'hFFFF_FFFF; b = 32'd1; #1;
        if (y !== 32'd0 || zero !== 1'b1) begin
            errors++; $display("FAIL add wraparound: y=%h zero=%b", y, zero);
        end
        op = `ALU_SUB; a = 32'd0; b = 32'd1; #1;
        if (y !== 32'hFFFF_FFFF || zero !== 1'b0) begin
            errors++; $display("FAIL sub underflow: y=%h", y);
        end
        op = `ALU_SUB; a = 32'd1234; b = 32'd1234; #1;
        if (zero !== 1'b1) begin
            errors++; $display("FAIL sub equal should set zero");
        end

        // Every op against every pair of edge values.
        foreach (OPS[i])
            foreach (EDGES[j])
                foreach (EDGES[k])
                    check(OPS[i], EDGES[j], EDGES[k]);

        // Random vectors.
        // Seeded so any failure is reproducible.
        repeat (2000)
            check(OPS[$urandom(seed) % 5], $urandom(seed), $urandom(seed));

        if (errors == 0)
            $display("PASS tb_alu (%0d checks)", checks + 3);
        else
            $fatal(1, "tb_alu: %0d errors", errors);
        $finish;
    end
endmodule
