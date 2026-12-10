// Self-checking testbench for the load-use hazard unit (rtl/hazard.sv).
// Directed cases for each rule (which instructions read rs1/rs2, x0,
// bubbles, non-load producers), then 20000 random cases against a
// reference model written separately here (a table per opcode rather than
// the unit's case statement).
`include "rv32i_defs.svh"

module tb_hazard;
    logic        id_valid, ex_valid, ex_mem_read, load_use;
    logic [31:0] id_instr;
    logic [4:0]  ex_rd;
    int          errors = 0, checks = 0;
    int          seed = 32'h00AA_2D32;

    hazard dut (
        .id_valid(id_valid), .id_instr(id_instr), .ex_valid(ex_valid),
        .ex_mem_read(ex_mem_read), .ex_rd(ex_rd), .load_use(load_use)
    );

    // Every major opcode (index k), and whether it reads rs1 / rs2, as one
    // table row each: {opcode, reads rs1, reads rs2}.
    localparam int NOPC = 11;
    function automatic logic [8:0] row(input int k);
        case (k)
            0:       return {`OPC_LUI,      1'b0, 1'b0};
            1:       return {`OPC_AUIPC,    1'b0, 1'b0};
            2:       return {`OPC_JAL,      1'b0, 1'b0};
            3:       return {`OPC_JALR,     1'b1, 1'b0};
            4:       return {`OPC_BRANCH,   1'b1, 1'b1};
            5:       return {`OPC_LOAD,     1'b1, 1'b0};
            6:       return {`OPC_STORE,    1'b1, 1'b1};
            7:       return {`OPC_OP_IMM,   1'b1, 1'b0};
            8:       return {`OPC_OP,       1'b1, 1'b1};
            9:       return {`OPC_MISC_MEM, 1'b0, 1'b0};
            default: return {`OPC_SYSTEM,   1'b0, 1'b0};
        endcase
    endfunction
    function automatic logic [6:0] opcs(input int k);
        logic [8:0] r;
        r = row(k);
        return r[8:2];
    endfunction
    function automatic bit reads1(input int k);
        logic [8:0] r;
        r = row(k);
        return r[1];
    endfunction
    function automatic bit reads2(input int k);
        logic [8:0] r;
        r = row(k);
        return r[0];
    endfunction

    // Any instruction word with the given opcode and register fields
    // (funct3/funct7/rd bits are irrelevant to the unit; fill them randomly).
    function automatic logic [31:0] mk(input logic [6:0] opc,
                                       input logic [4:0] rs1,
                                       input logic [4:0] rs2);
        logic [31:0] w;
        w = $urandom(seed);
        w[6:0]   = opc;
        w[19:15] = rs1;
        w[24:20] = rs2;
        return w;
    endfunction

    function automatic bit model(input int k);
        if (!id_valid || !ex_valid || !ex_mem_read || ex_rd == 0) return 0;
        return (reads1(k) && id_instr[19:15] == ex_rd) ||
               (reads2(k) && id_instr[24:20] == ex_rd);
    endfunction

    task automatic set(input bit iv, input logic [31:0] instr, input bit ev,
                       input bit emr, input logic [4:0] rd);
        id_valid = iv; id_instr = instr; ex_valid = ev; ex_mem_read = emr;
        ex_rd = rd;
        #1;
    endtask

    task automatic check(input string name, input bit exp);
        checks++;
        if (load_use !== exp) begin
            errors++;
            $display("FAIL %s: load_use=%b, expected %b (instr=%h rd=%0d idv=%b exv=%b mr=%b)",
                     name, load_use, exp, id_instr, ex_rd, id_valid, ex_valid,
                     ex_mem_read);
        end
    endtask

    initial begin
        // lw x5 in EX; each kind of consumer of x5 in ID
        for (int k = 0; k < NOPC; k++) begin
            set(1, mk(opcs(k), 5, 9), 1, 1, 5);
            check($sformatf("opcode %b rs1 match", opcs(k)), reads1(k));
            set(1, mk(opcs(k), 9, 5), 1, 1, 5);
            check($sformatf("opcode %b rs2 match", opcs(k)), reads2(k));
            set(1, mk(opcs(k), 9, 10), 1, 1, 5);
            check($sformatf("opcode %b no match", opcs(k)), 0);
        end

        // load into x0 never stalls, even if the consumer "reads" x0
        set(1, mk(`OPC_OP, 0, 0), 1, 1, 0);
        check("load to x0", 0);
        // producer is not a load: forwarding handles it
        set(1, mk(`OPC_OP, 5, 5), 1, 0, 5);
        check("ALU producer", 0);
        // bubbles on either side
        set(0, mk(`OPC_OP, 5, 5), 1, 1, 5);
        check("ID bubble", 0);
        set(1, mk(`OPC_OP, 5, 5), 0, 1, 5);
        check("EX bubble", 0);
        // load followed by a load through the loaded pointer
        set(1, mk(`OPC_LOAD, 7, 0), 1, 1, 7);
        check("pointer chase", 1);
        // store of the loaded value (rs2 = store data)
        set(1, mk(`OPC_STORE, 2, 7), 1, 1, 7);
        check("store loaded data", 1);

        // random, small register numbers so matches are common
        repeat (20000) begin
            int k;
            k = $urandom(seed) % NOPC;
            set($urandom(seed) % 2, mk(opcs(k),$urandom(seed) % 4,
                                       $urandom(seed) % 4),
                $urandom(seed) % 2, $urandom(seed) % 2, $urandom(seed) % 4);
            check("random", model(k));
        end

        if (errors == 0)
            $display("PASS tb_hazard (%0d checks)", checks);
        else
            $fatal(1, "tb_hazard: %0d errors", errors);
        $finish;
    end
endmodule
