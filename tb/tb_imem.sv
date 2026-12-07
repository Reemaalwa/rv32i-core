// Self-checking instruction memory testbench.
// Run plain, it checks the MEMFILE image (tb/data/imem_test.hex).
// Run with "+imem=tb/data/imem_alt.hex +alt", it checks that the plusarg
// override replaces the MEMFILE image completely.
module tb_imem;
    logic [31:0] addr, rdata;
    int errors = 0;
    int checks = 0;

    imem #(.DEPTH(64), .MEMFILE("tb/data/imem_test.hex")) dut (
        .addr(addr), .rdata(rdata)
    );

    task automatic expect_word(input logic [31:0] a, input logic [31:0] exp);
        addr = a;
        #1;
        checks++;
        if (rdata !== exp) begin
            errors++;
            $display("FAIL addr=%h: got %h, expected %h", a, rdata, exp);
        end
    endtask

    logic [31:0] img [0:63];     // expected contents, by word
    initial begin
        for (int i = 0; i < 64; i++) img[i] = 32'd0;
        if ($test$plusargs("alt")) begin
            img[0] = 32'h0000_006F;
            img[2] = 32'h0010_0073;
        end else begin
            img[0]  = 32'h0050_0093;
            img[1]  = 32'h00A0_0113;
            img[2]  = 32'h0020_81B3;
            img[3]  = 32'h4011_8233;
            img[4]  = 32'h0000_0073;
            img[5]  = 32'hDEAD_BEEF;
            img[16] = 32'hCAFE_F00D;
            img[17] = 32'h1234_5678;
            img[63] = 32'hFFFF_FFFF;
        end

        // Every word, at every byte offset: the low 2 address bits are
        // ignored and unloaded words read as zero.
        for (int w = 0; w < 64; w++)
            for (int b = 0; b < 4; b++)
                expect_word(32'(w * 4 + b), img[w]);

        // Past the end of memory reads as 0 (an illegal instruction),
        // including addresses that would alias if the index were truncated.
        expect_word(32'h0000_0100, 32'd0);
        expect_word(32'h0000_0108, 32'd0);   // would alias word 2
        expect_word(32'h0001_0000, 32'd0);   // would alias word 0
        expect_word(32'hFFFF_FFFC, 32'd0);

        if (errors == 0 && $test$plusargs("alt"))
            $display("PASS tb_imem +imem override (%0d checks)", checks);
        else if (errors == 0)
            $display("PASS tb_imem (%0d checks)", checks);
        else
            $fatal(1, "tb_imem: %0d errors", errors);
        $finish;
    end
endmodule
