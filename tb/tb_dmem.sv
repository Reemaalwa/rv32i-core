// Self-checking data memory testbench.
// The reference model is a plain byte array: stores write 1/2/4 bytes
// little-endian, loads gather bytes and extend. It never touches 32-bit
// words, so lane selection and merging in the RTL are checked independently.
module tb_dmem;
    localparam int DEPTH = 256;              // words
    localparam int BYTES = DEPTH * 4;

    logic        clk = 0;
    logic        we;
    logic [2:0]  funct3;
    logic [31:0] addr, wdata, rdata;
    int errors = 0;
    int checks = 0;
    int seed   = 32'hD3E3_0001;

    dmem #(.DEPTH(DEPTH)) dut (
        .clk(clk), .we(we), .funct3(funct3), .addr(addr), .wdata(wdata),
        .rdata(rdata)
    );

    always #5 clk = ~clk;

    logic [7:0] ref_mem [0:BYTES-1];

    function automatic int size_of(input logic [2:0] f);
        case (f[1:0])
            2'b00:   return 1;
            2'b01:   return 2;
            default: return 4;
        endcase
    endfunction

    function automatic logic [31:0] ref_load(input logic [2:0] f,
                                             input logic [31:0] a);
        logic [31:0] v;
        int n;
        n = size_of(f);
        v = 0;
        if (a >= BYTES) return 32'd0;
        for (int k = 0; k < n; k++) v[8*k +: 8] = ref_mem[a + k];
        if (!f[2] && n == 1 && v[7])  v[31:8]  = '1;   // lb sign extend
        if (!f[2] && n == 2 && v[15]) v[31:16] = '1;   // lh sign extend
        return v;
    endfunction

    // Store one value (we=1) or present a store with we=0 (must not write).
    task automatic store(input logic [2:0] f, input logic [31:0] a,
                         input logic [31:0] d, input logic en = 1'b1);
        @(negedge clk);
        we = en; funct3 = f; addr = a; wdata = d;
        @(negedge clk);
        we = 0;
        if (en && a < BYTES)
            for (int k = 0; k < size_of(f); k++) ref_mem[a + k] = d[8*k +: 8];
    endtask

    task automatic load(input logic [2:0] f, input logic [31:0] a);
        logic [31:0] exp;
        we = 0; funct3 = f; addr = a;
        #1;
        exp = ref_load(f, a);
        checks++;
        if (rdata !== exp) begin
            errors++;
            $display("FAIL load f3=%b addr=%h: got %h, expected %h",
                     f, a, rdata, exp);
        end
    endtask

    task automatic expect_eq(input logic [31:0] got, input logic [31:0] exp,
                             input string what);
        checks++;
        if (got !== exp) begin
            errors++;
            $display("FAIL %s: got %h, expected %h", what, got, exp);
        end
    endtask

    // Load the same address with every load type.
    task automatic load_all(input logic [31:0] a);
        load(3'b000, a); load(3'b100, a);
        if (a[0] == 1'b0) begin load(3'b001, a); load(3'b101, a); end
        if (a[1:0] == 2'b00) load(3'b010, a);
    endtask

    function automatic logic [31:0] rand_aligned(input logic [2:0] f);
        logic [31:0] a;
        a = $urandom(seed) % BYTES;
        return a & ~32'(size_of(f) - 1);
    endfunction

    logic [2:0] f;
    logic [31:0] a, d;

    initial begin
        we = 0; funct3 = 0; addr = 0; wdata = 0;
        for (int i = 0; i < BYTES; i++) ref_mem[i] = 8'd0;

        // ---- directed, hand-computed (independent of the model) ----------
        store(3'b010, 32'h10, 32'h1122_3344);                 // sw
        funct3 = 3'b000; addr = 32'h10; #1; expect_eq(rdata, 32'h44, "lb +0 little-endian");
        addr = 32'h13; #1;                  expect_eq(rdata, 32'h11, "lb +3");
        funct3 = 3'b001; addr = 32'h12; #1; expect_eq(rdata, 32'h1122, "lh +2");
        store(3'b000, 32'h11, 32'hFFFF_FF80);                 // sb 0x80 into byte 1
        funct3 = 3'b010; addr = 32'h10; #1; expect_eq(rdata, 32'h1122_8044, "sb merge");
        funct3 = 3'b000; addr = 32'h11; #1; expect_eq(rdata, 32'hFFFF_FF80, "lb sign-extends");
        funct3 = 3'b100; #1;                expect_eq(rdata, 32'h0000_0080, "lbu zero-extends");
        store(3'b001, 32'h12, 32'h0000_BEEF);                 // sh upper half
        funct3 = 3'b010; addr = 32'h10; #1; expect_eq(rdata, 32'hBEEF_8044, "sh merge");
        funct3 = 3'b001; addr = 32'h12; #1; expect_eq(rdata, 32'hFFFF_BEEF, "lh sign-extends");
        funct3 = 3'b101; #1;                expect_eq(rdata, 32'h0000_BEEF, "lhu zero-extends");
        store(3'b010, 32'h10, 32'h0, 1'b0);                   // we=0 must not write
        funct3 = 3'b010; addr = 32'h10; #1; expect_eq(rdata, 32'hBEEF_8044, "we=0 holds");
        store(3'b010, BYTES, 32'hFFFF_FFFF);                  // out of range: ignored
        funct3 = 3'b010; addr = 32'h0;  #1; expect_eq(rdata, 32'h0, "no alias to word 0");
        addr = BYTES; #1;                   expect_eq(rdata, 32'h0, "out of range reads 0");

        // ---- every byte offset, every store width x load type -------------
        for (int sf = 0; sf < 3; sf++)
            for (int o = 0; o < 4; o += size_of(3'(sf))) begin
                store(3'b010, 32'h40, 32'hA5A5_A5A5);
                store(3'(sf), 32'h40 + o, 32'hFEDC_BA98);
                for (int lo = 0; lo < 4; lo++) load_all(32'h40 + lo);
            end

        // ---- random stores and loads against the byte model --------------
        repeat (6000) begin
            int kind;
            kind = $urandom(seed) % 8;
            f = 3'($urandom(seed) % 3);
            d = $urandom(seed);
            if (kind < 3) begin
                store(f, rand_aligned(f), d);
            end else if (kind == 3) begin
                store(f, rand_aligned(f), d, 1'b0);           // disabled write
            end else if (kind == 4) begin
                store(f, BYTES + ($urandom(seed) % 4096) * 4, d); // out of range
            end else begin
                a = $urandom(seed) % BYTES;
                load_all(a);
            end
        end

        // ---- final full sweep: every byte of memory matches --------------
        for (int i = 0; i < BYTES; i += 4) load(3'b010, i);

        if (errors == 0)
            $display("PASS tb_dmem (%0d checks)", checks);
        else
            $fatal(1, "tb_dmem: %0d errors", errors);
        $finish;
    end
endmodule
