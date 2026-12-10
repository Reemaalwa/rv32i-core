// Core-level run harness: load a program, run it to halt, dump and check.
//
// Unlike tb_core_sc (which builds its programs inside the testbench), this
// harness runs any program image from disk, so programs from the assembler
// and the benchmarks can all go through the same entry point.
//
// Plusargs:
//   +imem=<file>      program image for $readmemh (required; loaded by imem)
//   +dmem=<file>      initial data memory image for $readmemh (optional)
//   +max_cycles=<n>   give up after n cycles (default 100000)
//   +expect=<file>    check the final state against an expectation file
//   +dump=<file>      write the final state in the expectation-file format
//   +trace=<file>     write a commit trace, one line per executed
//                     instruction (format below, shared with tools/rviss.py)
//   +console=<file>   write the memory-mapped console's bytes to a file
//                     (stores to 0x10000000; lines are also printed)
//   +quiet            do not print the register table
//
// Expectation / dump file format, one item per line, `#` starts a comment:
//   x<n> <hex>          register x<n> (1..31) holds this value
//   pc <hex>            the core halted at this pc
//   mem <addr> <hex>    32-bit word at this (word-aligned) byte address
// Lines not mentioned are not checked. A dump lists pc and all 31
// registers, so it can be trimmed into an expectation file.
//
// The run passes when the core reaches ECALL/EBREAK (`halt`) within the
// cycle limit and every expectation holds; otherwise it ends with $fatal,
// so make sees a failure.
//
// The same harness drives either core. By default it is the single-cycle
// core_sc; compiled with -DCORE_PIPE it is the pipelined core_pipe. The
// RET_* macros below name the instruction that retires (commits) at the
// next rising edge: for core_sc that is the one instruction in flight, for
// core_pipe it is the one in the WB stage (RET_VALID is low for bubbles).
`ifdef CORE_PIPE
  `define CORE_NAME   "core_pipe"
  `define RET_VALID   dut.wb_valid
  `define RET_PC      dut.wb_pc
  `define RET_INSTR   dut.wb_instr
  `define RET_RD_WE   dut.wb_reg_write
  `define RET_RD      dut.wb_rd
  `define RET_RD_VAL  dut.wb_val
  `define RET_ST_WE   dut.wb_st_we
  `define RET_ST_ADDR dut.wb_st_addr
  `define RET_ST_DATA dut.wb_st_data
  `define RET_ST_F3   dut.wb_st_funct3
  `define HALT_PC     dut.halt_pc
`else
  `define CORE_NAME   "core_sc"
  `define RET_VALID   1'b1
  `define RET_PC      dut.pc
  `define RET_INSTR   dut.instr
  `define RET_RD_WE   dut.reg_write
  `define RET_RD      dut.rd
  `define RET_RD_VAL  dut.wb_val
  `define RET_ST_WE   dut.dmem_we
  `define RET_ST_ADDR dut.dmem_addr
  `define RET_ST_DATA dut.dmem_wdata
  `define RET_ST_F3   dut.dmem_funct3
  `define HALT_PC     dut.pc
`endif

module tb_core_run;
    localparam int IMEM_WORDS = 4096;      // 16 KiB
    localparam int DMEM_WORDS = 4096;      // 16 KiB

    logic        clk = 0, rst = 1;
    logic [31:0] imem_addr, imem_rdata;
    logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;
    logic [2:0]  dmem_funct3;
    logic        dmem_we, dmem_re, halt;

`ifdef CORE_PIPE
    logic [31:0] halt_pc;
    core_pipe dut (
        .clk(clk), .rst(rst), .imem_addr(imem_addr), .imem_rdata(imem_rdata),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata),
        .dmem_funct3(dmem_funct3), .dmem_we(dmem_we), .dmem_re(dmem_re),
        .dmem_rdata(dmem_rdata), .halt(halt), .halt_pc(halt_pc)
    );
`else
    core_sc dut (
        .clk(clk), .rst(rst), .imem_addr(imem_addr), .imem_rdata(imem_rdata),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata),
        .dmem_funct3(dmem_funct3), .dmem_we(dmem_we), .dmem_re(dmem_re),
        .dmem_rdata(dmem_rdata), .halt(halt)
    );
`endif
    imem #(.DEPTH(IMEM_WORDS)) im (.addr(imem_addr), .rdata(imem_rdata));
    dmem #(.DEPTH(DMEM_WORDS)) dm (
        .clk(clk), .we(dmem_we), .funct3(dmem_funct3), .addr(dmem_addr),
        .wdata(dmem_wdata), .rdata(dmem_rdata)
    );

    always #5 clk = ~clk;

    string imem_file, dmem_file, expect_file, dump_file, trace_file;
    int    trace_fd = 0;
    int    max_cycles = 100000;
    int    errors = 0, checks = 0;

    function automatic logic [31:0] reg_val(input int r);
        return (r == 0) ? 32'd0 : dut.rf.regs[r];
    endfunction

    function automatic logic [31:0] mem_word(input logic [31:0] addr);
        return (addr / 4 < DMEM_WORDS) ? dm.mem[addr / 4] : 32'd0;
    endfunction

    // True if s holds only spaces, tabs and line endings.
    function automatic bit is_blank(input string s);
        for (int i = 0; i < s.len(); i++)
            if (s[i] != " " && s[i] != "\t" && s[i] != "\n" && s[i] != "\r")
                return 0;
        return 1;
    endfunction

    // Drop everything from the first `#`.
    function automatic string strip_comment(input string s);
        for (int i = 0; i < s.len(); i++)
            if (s[i] == "#") begin
                if (i == 0) return "";
                return s.substr(0, i - 1);
            end
        return s;
    endfunction

    task automatic fail(input string msg);
        errors++;
        $display("FAIL %s", msg);
    endtask

    // Icarus' $fgets only fills a packed vector (right-justified, unused
    // leading bytes zero); turn that into a string without the line ending.
    localparam int LINE_MAX = 256;
    function automatic string vec_to_string(input logic [8*LINE_MAX-1:0] raw);
        string s;
        logic [7:0] c;
        s = "";
        for (int i = LINE_MAX - 1; i >= 0; i--) begin
            c = raw[8*i +: 8];
            if (c != 8'd0 && c != 8'h0A && c != 8'h0D)
                s = $sformatf("%s%c", s, c);
        end
        return s;
    endfunction

    task automatic check_expectations(input string file);
        int          fd, lineno, r;
        logic [8*LINE_MAX-1:0] raw;
        string       body;
        logic [31:0] a, v;
        fd = $fopen(file, "r");
        if (fd == 0) $fatal(1, "tb_core_run: cannot open expect file %s", file);
        lineno = 0;
        raw = '0;
        while ($fgets(raw, fd) > 0) begin
            lineno++;
            body = strip_comment(vec_to_string(raw));
            raw = '0;
            if (!is_blank(body)) checks++;
            if (is_blank(body)) begin
                // comment or empty line
            end else if ($sscanf(body, "x%d %h", r, v) == 2 && r >= 1 && r <= 31) begin
                if (reg_val(r) !== v)
                    fail($sformatf("%s:%0d: x%0d=%h, expected %h", file,
                                   lineno, r, reg_val(r), v));
            end else if ($sscanf(body, "pc %h", v) == 1) begin
                if (`HALT_PC !== v)
                    fail($sformatf("%s:%0d: pc=%h, expected %h", file, lineno,
                                   `HALT_PC, v));
            end else if ($sscanf(body, "mem %h %h", a, v) == 2) begin
                if (a[1:0] != 2'b00 || a / 4 >= DMEM_WORDS)
                    fail($sformatf("%s:%0d: bad mem address %h", file, lineno, a));
                else if (mem_word(a) !== v)
                    fail($sformatf("%s:%0d: mem[%h]=%h, expected %h", file,
                                   lineno, a, mem_word(a), v));
            end else
                fail($sformatf("%s:%0d: cannot parse \"%s\"", file, lineno, body));
        end
        $fclose(fd);
    endtask

    task automatic write_dump(input string file);
        int fd;
        fd = $fopen(file, "w");
        if (fd == 0) $fatal(1, "tb_core_run: cannot write dump file %s", file);
        $fdisplay(fd, "# final state of %s", imem_file);
        $fdisplay(fd, "pc %h", `HALT_PC);
        for (int r = 1; r < 32; r++) $fdisplay(fd, "x%0d %h", r, reg_val(r));
        $fclose(fd);
    endtask

    // Commit trace: one line for the instruction that retires this cycle,
    // in the same format as tools/rviss.py --trace:
    //   <pc> <instr>[ x<rd> <value>][ s<b|h|w> <addr> <data>]
    // The register field is the write-back value (x0 writes are dropped);
    // the store field is the byte address and the data masked to the store
    // width. The halting ECALL/EBREAK gets a line with neither field.
    task automatic trace_commit();
        string       s;
        logic [31:0] sdata;
        s = $sformatf("%h %h", `RET_PC, `RET_INSTR);
        if (`RET_RD_WE && `RET_RD != 5'd0)
            s = {s, $sformatf(" x%0d %h", `RET_RD, `RET_RD_VAL)};
        if (`RET_ST_WE) begin
            case (`RET_ST_F3 & 3'b011)
                3'b000:  sdata = {24'd0, `RET_ST_DATA[7:0]};
                3'b001:  sdata = {16'd0, `RET_ST_DATA[15:0]};
                default: sdata = `RET_ST_DATA;
            endcase
            s = {s, $sformatf(" s%s %h %h",
                              ((`RET_ST_F3 & 3'b011) == 3'b000) ? "b" :
                              ((`RET_ST_F3 & 3'b011) == 3'b001) ? "h" : "w",
                              `RET_ST_ADDR, sdata)};
        end
        $fdisplay(trace_fd, "%s", s);
    endtask

    // Memory-mapped console: a store of any width to CONSOLE sends its low
    // byte out. The address is past the end of dmem, so the store changes
    // no memory and loads from it read 0 (same model as tools/rviss.py).
    // Complete lines are shown as "console: ..." as they are printed;
    // +console=<file> also writes the raw bytes to a file.
    localparam logic [31:0] CONSOLE = 32'h1000_0000;
    string console_file, console_line = "";
    int    console_fd = 0;

    task automatic console_put(input logic [7:0] ch);
        if (console_fd != 0) $fwrite(console_fd, "%c", ch);
        if (ch == 8'h0A) begin
            $display("console: %s", console_line);
            console_line = "";
        end else
            console_line = $sformatf("%s%c", console_line, ch);
    endtask

    task automatic print_regs();
        for (int r = 0; r < 32; r += 4)
            $display("  x%-2d %h   x%-2d %h   x%-2d %h   x%-2d %h",
                     r, reg_val(r), r + 1, reg_val(r + 1),
                     r + 2, reg_val(r + 2), r + 3, reg_val(r + 3));
    endtask

    initial begin
        int cycles, retired;
        if (!$value$plusargs("imem=%s", imem_file))
            $fatal(1, "tb_core_run: no program, use +imem=<file.hex>");
        if ($value$plusargs("max_cycles=%d", max_cycles))
            $display("tb_core_run: cycle limit %0d", max_cycles);
        #1;     // after the memories' own initial blocks
        if ($value$plusargs("dmem=%s", dmem_file))
            $readmemh(dmem_file, dm.mem);

        if ($value$plusargs("trace=%s", trace_file)) begin
            trace_fd = $fopen(trace_file, "w");
            if (trace_fd == 0)
                $fatal(1, "tb_core_run: cannot write trace file %s", trace_file);
        end
        if ($value$plusargs("console=%s", console_file)) begin
            console_fd = $fopen(console_file, "wb");   // raw bytes, no CRLF
            if (console_fd == 0)
                $fatal(1, "tb_core_run: cannot write console file %s",
                       console_file);
        end

        rst = 1;
        @(posedge clk); @(posedge clk);
        @(negedge clk) rst = 0;
        // At each falling edge the retiring instruction's control and data
        // signals are settled; it commits at the next rising edge. Stores
        // (and so console output) happen when the store is in the memory
        // stage, which for core_sc is the same cycle.
        // (Icarus has no `break`, so the trace of the halting instruction
        // is written after the loop.)
        cycles = 0;
        retired = 0;
        while (!halt && cycles < max_cycles) begin
            if (`RET_VALID) begin
                if (trace_fd != 0) trace_commit();
                retired++;
            end
            if (dut.dmem_we && dut.dmem_addr == CONSOLE)
                console_put(dut.dmem_wdata[7:0]);
            @(negedge clk);
            cycles++;
        end
        if (trace_fd != 0 && halt) trace_commit();
        if (trace_fd != 0) $fclose(trace_fd);
        if (console_line.len() > 0) $display("console: %s", console_line);
        if (console_fd != 0) $fclose(console_fd);

        if (!halt)
            fail($sformatf("%s: no ECALL/EBREAK within %0d cycles (%s)",
                           imem_file, max_cycles, `CORE_NAME));
        else
            $display("tb_core_run: %s halted at pc=%h after %0d instructions, %0d cycles (%s)",
                     imem_file, `HALT_PC, retired, cycles, `CORE_NAME);
        if (!$test$plusargs("quiet")) print_regs();

        if ($value$plusargs("dump=%s", dump_file)) write_dump(dump_file);
        if ($value$plusargs("expect=%s", expect_file))
            check_expectations(expect_file);

        if (errors == 0)
            $display("PASS tb_core_run %s (%0d checks)", imem_file, checks);
        else
            $fatal(1, "tb_core_run: %s: %0d errors", imem_file, errors);
        $finish;
    end
endmodule
