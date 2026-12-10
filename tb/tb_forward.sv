// Self-checking testbench for the forwarding select logic (rtl/forward.sv).
// Directed cases for each rule (MEM beats WB, x0 never forwarded, bubbles
// and non-writing instructions never forward, the two operands are
// independent), then 20000 random cases against a reference model written
// separately here.
`include "rv32i_defs.svh"

module tb_forward;
    logic [4:0] ex_rs1, ex_rs2, mem_rd, wb_rd;
    logic       mem_valid, mem_reg_write, wb_valid, wb_reg_write;
    logic [1:0] fwd_a, fwd_b;
    int         errors = 0, checks = 0;
    int         seed = 32'h00F0_4A4D;

    forward dut (
        .ex_rs1(ex_rs1), .ex_rs2(ex_rs2), .mem_valid(mem_valid),
        .mem_reg_write(mem_reg_write), .mem_rd(mem_rd), .wb_valid(wb_valid),
        .wb_reg_write(wb_reg_write), .wb_rd(wb_rd), .fwd_a(fwd_a),
        .fwd_b(fwd_b)
    );

    // Reference model: which stage holds the newest pending write of rs?
    function automatic logic [1:0] model(input logic [4:0] rs);
        logic [1:0] sel;
        sel = `FWD_NONE;
        if (rs != 0) begin
            if (wb_valid && wb_reg_write && wb_rd == rs)    sel = `FWD_WB;
            if (mem_valid && mem_reg_write && mem_rd == rs) sel = `FWD_MEM;
        end
        return sel;
    endfunction

    task automatic expect_sel(input string name, input logic [1:0] got,
                              input logic [1:0] exp);
        checks++;
        if (got !== exp) begin
            errors++;
            $display("FAIL %s: got %0d, expected %0d (rs1=%0d rs2=%0d mem v%0b w%0b rd%0d wb v%0b w%0b rd%0d)",
                     name, got, exp, ex_rs1, ex_rs2, mem_valid, mem_reg_write,
                     mem_rd, wb_valid, wb_reg_write, wb_rd);
        end
    endtask

    task automatic set(input logic [4:0] rs1, input logic [4:0] rs2,
                       input logic mv, input logic mw, input logic [4:0] mrd,
                       input logic wv, input logic ww, input logic [4:0] wrd);
        ex_rs1 = rs1; ex_rs2 = rs2;
        mem_valid = mv; mem_reg_write = mw; mem_rd = mrd;
        wb_valid = wv; wb_reg_write = ww; wb_rd = wrd;
        #1;
    endtask

    task automatic check(input string name, input logic [1:0] exp_a,
                         input logic [1:0] exp_b);
        expect_sel({name, " fwd_a"}, fwd_a, exp_a);
        expect_sel({name, " fwd_b"}, fwd_b, exp_b);
    endtask

    initial begin
        // nothing in flight writes rs1/rs2
        set(5, 6, 1, 1, 7, 1, 1, 8);
        check("no match", `FWD_NONE, `FWD_NONE);

        // single producers
        set(5, 6, 1, 1, 5, 0, 0, 0);
        check("MEM -> rs1", `FWD_MEM, `FWD_NONE);
        set(5, 6, 0, 0, 0, 1, 1, 6);
        check("WB -> rs2", `FWD_NONE, `FWD_WB);
        set(5, 5, 1, 1, 5, 0, 0, 0);
        check("MEM -> both", `FWD_MEM, `FWD_MEM);

        // MEM holds the younger write: it wins over WB
        set(5, 5, 1, 1, 5, 1, 1, 5);
        check("MEM beats WB", `FWD_MEM, `FWD_MEM);
        set(5, 6, 1, 1, 6, 1, 1, 5);
        check("MEM->rs2, WB->rs1", `FWD_WB, `FWD_MEM);

        // x0 is never forwarded, even with a "write" to it in flight
        set(0, 0, 1, 1, 0, 1, 1, 0);
        check("x0", `FWD_NONE, `FWD_NONE);

        // bubbles and non-writing instructions (stores, branches) never forward
        set(5, 5, 0, 1, 5, 0, 1, 5);
        check("bubbles", `FWD_NONE, `FWD_NONE);
        set(5, 5, 1, 0, 5, 1, 0, 5);
        check("no reg_write", `FWD_NONE, `FWD_NONE);
        set(5, 5, 1, 0, 5, 1, 1, 5);
        check("MEM not writing, WB writing", `FWD_WB, `FWD_WB);

        // random, with small register numbers so matches are common
        repeat (20000) begin
            set($urandom(seed) % 4, $urandom(seed) % 4,
                $urandom(seed) % 2, $urandom(seed) % 2, $urandom(seed) % 4,
                $urandom(seed) % 2, $urandom(seed) % 2, $urandom(seed) % 4);
            check("random", model(ex_rs1), model(ex_rs2));
        end

        if (errors == 0)
            $display("PASS tb_forward (%0d checks)", checks);
        else
            $fatal(1, "tb_forward: %0d errors", errors);
        $finish;
    end
endmodule
