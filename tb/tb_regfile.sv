// Self-checking register file testbench.
// Directed checks (reset, x0, write timing, port independence) followed by
// random read/write traffic compared against a shadow array. A second
// instance with BYPASS=1 sees the same inputs and is checked throughout for
// write-before-read behaviour.
module tb_regfile;
    logic        clk = 0;
    logic        rst;
    logic [4:0]  rs1, rs2, rd;
    logic [31:0] rd1, rd2, wd;
    logic        we;
    int          errors = 0;
    int          checks = 0;
    int          seed   = 32'h0BADF00D;
    logic [31:0] shadow [0:31];

    regfile dut (.clk(clk), .rst(rst), .rs1(rs1), .rs2(rs2), .rd1(rd1),
                 .rd2(rd2), .we(we), .rd(rd), .wd(wd));

    // Same inputs into a BYPASS=1 instance (write-before-read). Its reads
    // must equal the plain instance's, except that a read of the register
    // being written (not x0) returns wd.
    logic [31:0] bp_rd1, bp_rd2;
    regfile #(.BYPASS(1'b1)) dut_bp (
        .clk(clk), .rst(rst), .rs1(rs1), .rs2(rs2), .rd1(bp_rd1),
        .rd2(bp_rd2), .we(we), .rd(rd), .wd(wd));

    function automatic logic [31:0] bp_expect(input logic [4:0] rs);
        if (rs == 5'd0)                 return 32'd0;
        if (we && rd == rs)             return wd;
        return shadow[rs];
    endfunction

    task automatic check_bypass(input string tag);
        expect_eq({tag, " bypass rd1"}, bp_rd1, bp_expect(rs1));
        expect_eq({tag, " bypass rd2"}, bp_rd2, bp_expect(rs2));
    endtask

    always #5 clk = ~clk;

    task automatic expect_eq(input string name, input logic [31:0] got,
                             input logic [31:0] exp);
        checks++;
        if (got !== exp) begin
            errors++;
            $display("FAIL %s: got %h, expected %h", name, got, exp);
        end
    endtask

    // Drive a write that commits on the next rising edge.
    task automatic write(input logic [4:0] r, input logic [31:0] v);
        @(negedge clk);
        we = 1; rd = r; wd = v;
        @(negedge clk);
        we = 0;
        if (r != 0) shadow[r] = v;
    endtask

    // Check both read ports against the shadow model for every register.
    task automatic check_all(input string tag);
        for (int r = 0; r < 32; r++) begin
            rs1 = r[4:0]; rs2 = 5'(31 - r);
            #1;
            expect_eq($sformatf("%s rd1 x%0d", tag, r), rd1, shadow[r]);
            expect_eq($sformatf("%s rd2 x%0d", tag, 31 - r), rd2, shadow[31 - r]);
            check_bypass(tag);
        end
    endtask

    initial begin
        for (int r = 0; r < 32; r++) shadow[r] = 32'd0;
        we = 0; rd = 0; wd = 0; rs1 = 0; rs2 = 0;

        // Reset clears everything.
        rst = 1;
        @(negedge clk); @(negedge clk);
        rst = 0;
        check_all("after reset");

        // x0 ignores writes.
        write(5'd0, 32'hDEAD_BEEF);
        rs1 = 0; rs2 = 0; #1;
        expect_eq("x0 rd1 after write", rd1, 32'd0);
        expect_eq("x0 rd2 after write", rd2, 32'd0);

        // Write is synchronous: not visible before the clock edge.
        @(negedge clk);
        we = 1; rd = 5'd7; wd = 32'h1234_5678; rs1 = 5'd7;
        #1;
        expect_eq("x7 before edge", rd1, 32'd0);
        // ...but the bypass instance already shows it on the read port.
        expect_eq("x7 bypass before edge", bp_rd1, 32'h1234_5678);
        @(posedge clk); #1;
        expect_eq("x7 after edge", rd1, 32'h1234_5678);
        expect_eq("x7 bypass after edge", bp_rd1, 32'h1234_5678);
        we = 0; shadow[7] = 32'h1234_5678;

        // Bypass: both ports at once, never for x0, and not when we=0.
        @(negedge clk);
        we = 1; rd = 5'd9; wd = 32'hCAFE_0009; rs1 = 5'd9; rs2 = 5'd9; #1;
        expect_eq("x9 bypass both ports rd1", bp_rd1, 32'hCAFE_0009);
        expect_eq("x9 bypass both ports rd2", bp_rd2, 32'hCAFE_0009);
        expect_eq("x9 plain still old", rd1, 32'd0);
        we = 0; #1;
        expect_eq("x9 no bypass with we=0", bp_rd1, 32'd0);
        rd = 5'd0; wd = 32'hFFFF_FFFF; we = 1; rs1 = 5'd0; rs2 = 5'd0; #1;
        expect_eq("x0 never bypassed rd1", bp_rd1, 32'd0);
        expect_eq("x0 never bypassed rd2", bp_rd2, 32'd0);
        we = 0;

        // we=0 must not write.
        @(negedge clk);
        rd = 5'd7; wd = 32'hFFFF_FFFF; we = 0;
        @(negedge clk);
        rs1 = 5'd7; #1;
        expect_eq("x7 unchanged with we=0", rd1, 32'h1234_5678);

        // Every register holds a unique value; both ports read independently.
        for (int r = 1; r < 32; r++) write(r[4:0], 32'hA000_0000 | r);
        check_all("unique values");

        // Random traffic against the shadow model (includes writes to x0).
        repeat (2000) begin
            @(negedge clk);
            we  = $urandom(seed) % 2;
            rd  = $urandom(seed);
            wd  = $urandom(seed);
            rs1 = $urandom(seed);
            rs2 = $urandom(seed);
            #1;
            expect_eq("random rd1", rd1, shadow[rs1]);
            expect_eq("random rd2", rd2, shadow[rs2]);
            check_bypass("random");
            @(posedge clk);
            if (we && rd != 0) shadow[rd] = wd;
        end
        @(negedge clk); we = 0;
        check_all("after random");

        // Reset clears again after traffic.
        rst = 1;
        @(negedge clk);
        rst = 0;
        for (int r = 0; r < 32; r++) shadow[r] = 32'd0;
        check_all("after second reset");

        if (errors == 0)
            $display("PASS tb_regfile (%0d checks)", checks);
        else
            $fatal(1, "tb_regfile: %0d errors", errors);
        $finish;
    end
endmodule
