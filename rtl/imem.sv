// Instruction memory: DEPTH x 32-bit words, read combinationally.
//
// Byte-addressed like the rest of the core: addr[1:0] are ignored (fetches
// are always word aligned in RV32I without the C extension). Addresses past
// the end of the memory read as 0, which the decoder flags as illegal, so a
// runaway PC stops the core instead of wrapping around silently.
//
// Program loading ($readmemh, so hex words, `//` comments and `@addr`
// word-address directives are allowed):
//   - parameter MEMFILE, if not empty, is loaded at time 0;
//   - a +imem=<file> plusarg overrides it, so one compiled simulation can run
//     many programs.
// Unloaded words are 0.
module imem #(
    parameter int DEPTH   = 4096,           // words (16 KiB)
    parameter     MEMFILE = ""
) (
    input  logic [31:0] addr,
    output logic [31:0] rdata
);
    localparam int AW = $clog2(DEPTH);

    logic [31:0] mem [0:DEPTH-1];
    logic [8*256-1:0] plusarg_file;

    initial begin
        for (int i = 0; i < DEPTH; i++) mem[i] = 32'd0;
        if ($value$plusargs("imem=%s", plusarg_file))
            $readmemh(plusarg_file, mem);
        else if (MEMFILE != "")
            $readmemh(MEMFILE, mem);
    end

    logic [29:0] word;
    assign word  = addr[31:2];
    assign rdata = (word < DEPTH) ? mem[word[AW-1:0]] : 32'd0;
endmodule
