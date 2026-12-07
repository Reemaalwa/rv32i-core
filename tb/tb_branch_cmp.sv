// Self-checking branch comparator testbench.
// The reference compares via subtraction flags (as a flags-based CPU would)
// instead of Verilog's signed/unsigned operators:
//   d = a - b (33-bit); eq = (d == 0); ltu = borrow; lt = N xor V.
// Checked for every funct3 on all pairs of edge values and on random
// pairs, including pairs with equal high bits to stress the low bits.
module tb_branch_cmp;
    logic [2:0]  funct3;
    logic [31:0] a, b;
    logic        taken;
    int          errors = 0;
    int          checks = 0;
    int          seed   = 32'hB4A1_C400;

    branch_cmp dut (.funct3(funct3), .a(a), .b(b), .taken(taken));

    function automatic logic ref_taken(input logic [2:0] f,
                                       input logic [31:0] x,
                                       input logic [31:0] y);
        logic [32:0] d;
        logic eq, ltu, n, v, lt;
        d   = {1'b0, x} - {1'b0, y};
        eq  = (d[31:0] == 32'd0);
        ltu = d[32];                                // borrow out
        n   = d[31];
        v   = (x[31] != y[31]) && (d[31] != x[31]); // signed overflow
        lt  = n ^ v;
        case (f)
            3'b000:  return eq;
            3'b001:  return !eq;
            3'b100:  return lt;
            3'b101:  return !lt;
            3'b110:  return ltu;
            3'b111:  return !ltu;
            default: return 1'b0;
        endcase
    endfunction

    task automatic check(input logic [2:0] f, input logic [31:0] x,
                         input logic [31:0] y);
        logic exp;
        funct3 = f; a = x; b = y;
        #1;
        exp = ref_taken(f, x, y);
        checks++;
        if (taken !== exp) begin
            errors++;
            $display("FAIL funct3=%b a=%h b=%h: got %b, expected %b",
                     f, x, y, taken, exp);
        end
    endtask

    logic [31:0] edges [0:9];

    initial begin
        edges[0] = 32'h0000_0000; edges[1] = 32'h0000_0001;
        edges[2] = 32'hFFFF_FFFF; edges[3] = 32'hFFFF_FFFE;
        edges[4] = 32'h7FFF_FFFF; edges[5] = 32'h8000_0000;
        edges[6] = 32'h8000_0001; edges[7] = 32'h7FFF_FFFE;
        edges[8] = 32'h0000_8000; edges[9] = 32'h1234_5678;

        // Hand-computed directed cases (independent of both models).
        funct3 = 3'b100; a = 32'hFFFF_FFFF; b = 32'd1; #1;   // -1 < 1
        checks++; if (taken !== 1'b1) begin errors++; $display("FAIL blt -1,1"); end
        funct3 = 3'b110; #1;                                 // 0xffffffff <u 1? no
        checks++; if (taken !== 1'b0) begin errors++; $display("FAIL bltu -1,1"); end
        funct3 = 3'b101; a = 32'h8000_0000; b = 32'h7FFF_FFFF; #1; // INT_MIN >= INT_MAX? no
        checks++; if (taken !== 1'b0) begin errors++; $display("FAIL bge min,max"); end
        funct3 = 3'b111; #1;                                 // 0x80000000 >=u 0x7fffffff
        checks++; if (taken !== 1'b1) begin errors++; $display("FAIL bgeu min,max"); end
        funct3 = 3'b001; a = 32'd5; b = 32'd5; #1;           // bne equal
        checks++; if (taken !== 1'b0) begin errors++; $display("FAIL bne 5,5"); end

        for (int f = 0; f < 8; f++) begin
            foreach (edges[i])
                foreach (edges[j])
                    check(3'(f), edges[i], edges[j]);
            repeat (3000) begin
                logic [31:0] x, y;
                x = $urandom(seed);
                y = $urandom(seed);
                check(3'(f), x, y);
                check(3'(f), x, x);                          // equal
                check(3'(f), x, {x[31:8], y[7:0]});          // close values
                check(3'(f), x, {~x[31], x[30:0]});          // sign differs
            end
        end

        if (errors == 0)
            $display("PASS tb_branch_cmp (%0d checks)", checks);
        else
            $fatal(1, "tb_branch_cmp: %0d errors", errors);
        $finish;
    end
endmodule
