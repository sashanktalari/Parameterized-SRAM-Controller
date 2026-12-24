// ============================================================================
// Testbench:   sram_model_tb
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 2 — Parameterized SRAM Memory Model Unit Verification
// Description: Self-checking, parameterizable unit testbench for sram_model.v.
//              Uses an independent byte-level reference memory and latency
//              pipeline model to verify normal/consecutive/back-to-back reads
//              and writes, byte enables, partial-word writes, configurable
//              READ_LATENCY, boundary addresses, invalid address and we&&re
//              conflict handling, reset (clearing outputs while preserving
//              memory), optional INIT_FILE loading, and reproducible random
//              stress sequences.
//
// Parameters can be overridden at compile time with iverilog -P flags:
//   -Psram_model_tb.DATA_WIDTH=...
//   -Psram_model_tb.ADDR_WIDTH=...
//   -Psram_model_tb.MEM_DEPTH=...
//   -Psram_model_tb.READ_LATENCY=...
//   -Psram_model_tb.TEST_INIT_HEX=...
//   -Psram_model_tb.INIT_FILE=...
// ============================================================================

`timescale 1ns/1ps

module sram_model_tb;

    // ------------------------------------------------------------------------
    // Configurable Parameters (override via -P in regression script)
    // ------------------------------------------------------------------------
    parameter integer DATA_WIDTH    = 32;
    parameter integer ADDR_WIDTH    = 8;
    parameter integer MEM_DEPTH     = 256;
    parameter integer READ_LATENCY  = 1;
    parameter         INIT_FILE     = "";
    parameter integer TEST_INIT_HEX = 0;

    localparam integer BYTE_EN_W = DATA_WIDTH / 8;

    // ------------------------------------------------------------------------
    // DUT Interface Signals
    // ------------------------------------------------------------------------
    reg                   clk;
    reg                   rst;
    reg                   cs;
    reg                   we;
    reg                   re;
    reg  [ADDR_WIDTH-1:0] addr;
    reg  [DATA_WIDTH-1:0] wdata;
    reg  [BYTE_EN_W-1:0]  be;
    wire [DATA_WIDTH-1:0] rdata;
    wire                  rvalid;
    wire                  addr_err;

    // ------------------------------------------------------------------------
    // Independent Golden Reference Model (Byte-Addressed + Latency Pipeline)
    // ------------------------------------------------------------------------
    reg [7:0]            ref_bytes [0:(MEM_DEPTH * BYTE_EN_W) - 1];
    reg [DATA_WIDTH-1:0] ref_pipe_data  [0:READ_LATENCY - 1];
    reg                  ref_pipe_valid [0:READ_LATENCY - 1];
    reg                  ref_err;

    reg [DATA_WIDTH-1:0] exp_rdata;
    reg                  exp_rvalid;
    reg                  exp_addr_err;

    // ------------------------------------------------------------------------
    // Verification Counters
    // ------------------------------------------------------------------------
    integer total_tests;
    integer pass_count;
    integer fail_count;
    integer seed;
    integer k;
    integer lane;
    integer p;
    integer b;

    reg [ADDR_WIDTH-1:0] r_addr;
    reg [DATA_WIDTH-1:0] r_wdata;
    reg [BYTE_EN_W-1:0]  r_be;
    reg [31:0]           rng;
    reg [DATA_WIDTH-1:0] pat_a;
    reg [DATA_WIDTH-1:0] pat_b;
    reg [DATA_WIDTH-1:0] pat_c;

    reg [1023:0] vcd_path;

    // ------------------------------------------------------------------------
    // Instantiate Device Under Test (DUT)
    // ------------------------------------------------------------------------
    localparam DUT_INIT_FILE = (TEST_INIT_HEX != 0) ? "simulation/programs/sram_init_demo.hex" : INIT_FILE;

    sram_model #(
        .DATA_WIDTH   (DATA_WIDTH),
        .ADDR_WIDTH   (ADDR_WIDTH),
        .MEM_DEPTH    (MEM_DEPTH),
        .READ_LATENCY (READ_LATENCY),
        .INIT_FILE    (DUT_INIT_FILE),
        .INIT_ZERO    (1)
    ) dut (
        .clk      (clk),
        .rst      (rst),
        .cs       (cs),
        .we       (we),
        .re       (re),
        .addr     (addr),
        .wdata    (wdata),
        .be       (be),
        .rdata    (rdata),
        .rvalid   (rvalid),
        .addr_err (addr_err)
    );

    // ------------------------------------------------------------------------
    // Clock Generator: 10 ns period (100 MHz)
    // ------------------------------------------------------------------------
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // ------------------------------------------------------------------------
    // VCD Waveform Dump (supports +VCD=<path> plusarg)
    // ------------------------------------------------------------------------
    initial begin
        if (!$value$plusargs("VCD=%s", vcd_path)) begin
            vcd_path = "simulation/waveforms/sram_model_default.vcd";
        end
        $dumpfile(vcd_path);
        $dumpvars(0, sram_model_tb);
    end

    // ------------------------------------------------------------------------
    // Helper: Assemble Reference Word from Byte Array
    // ------------------------------------------------------------------------
    function [DATA_WIDTH-1:0] get_ref_word;
        input integer waddr;
        integer fb;
        begin
            get_ref_word = {DATA_WIDTH{1'b0}};
            for (fb = 0; fb < BYTE_EN_W; fb = fb + 1) begin
                get_ref_word[fb*8 +: 8] = ref_bytes[waddr*BYTE_EN_W + fb];
            end
        end
    endfunction

    // ------------------------------------------------------------------------
    // Helper: Pattern Generator Scaled to DATA_WIDTH
    // ------------------------------------------------------------------------
    function [DATA_WIDTH-1:0] make_pattern;
        input [7:0] seed_byte;
        integer mb;
        begin
            make_pattern = {DATA_WIDTH{1'b0}};
            for (mb = 0; mb < BYTE_EN_W; mb = mb + 1) begin
                make_pattern[mb*8 +: 8] = seed_byte + mb[7:0];
            end
        end
    endfunction

    // ------------------------------------------------------------------------
    // Cycle-Accurate Drive, Golden Model Step, and Strict Output Check
    // ------------------------------------------------------------------------
    task step_cycle;
        input                  t_rst;
        input                  t_cs;
        input                  t_we;
        input                  t_re;
        input [ADDR_WIDTH-1:0] t_addr;
        input [DATA_WIDTH-1:0] t_wdata;
        input [BYTE_EN_W-1:0]  t_be;
        input [319:0]          label;
        reg                    in_rng;
        reg                    conflict;
        reg                    v_wr;
        reg                    v_rd;
        integer                sb;
        integer                sp;
        begin
            @(negedge clk);
            rst   = t_rst;
            cs    = t_cs;
            we    = t_we;
            re    = t_re;
            addr  = t_addr;
            wdata = t_wdata;
            be    = t_be;

            @(posedge clk);
            // Update golden reference model for this rising clock edge
            if (t_rst) begin
                for (sp = 0; sp < READ_LATENCY; sp = sp + 1) begin
                    ref_pipe_data[sp]  = {DATA_WIDTH{1'b0}};
                    ref_pipe_valid[sp] = 1'b0;
                end
                ref_err = 1'b0;
            end else begin
                in_rng   = (t_addr < MEM_DEPTH);
                conflict = t_cs && t_we && t_re;
                v_wr     = t_cs && t_we && !t_re && in_rng;
                v_rd     = t_cs && t_re && !t_we && in_rng;
                ref_err  = t_cs && (t_we || t_re) && (!in_rng || conflict);

                // Shift read latency pipeline
                for (sp = READ_LATENCY - 1; sp > 0; sp = sp - 1) begin
                    ref_pipe_data[sp]  = ref_pipe_data[sp - 1];
                    ref_pipe_valid[sp] = ref_pipe_valid[sp - 1];
                end

                if (v_rd) begin
                    ref_pipe_data[0]  = get_ref_word(t_addr);
                    ref_pipe_valid[0] = 1'b1;
                end else begin
                    ref_pipe_data[0]  = {DATA_WIDTH{1'b0}};
                    ref_pipe_valid[0] = 1'b0;
                end

                // Commit byte-enable write after sampling read (we & re mutex)
                if (v_wr) begin
                    for (sb = 0; sb < BYTE_EN_W; sb = sb + 1) begin
                        if (t_be[sb]) begin
                            ref_bytes[t_addr*BYTE_EN_W + sb] = t_wdata[sb*8 +: 8];
                        end
                    end
                end
            end

            exp_rdata    = ref_pipe_data[READ_LATENCY - 1];
            exp_rvalid   = ref_pipe_valid[READ_LATENCY - 1];
            exp_addr_err = ref_err;

            #1; // Wait for nonblocking updates to settle

            total_tests = total_tests + 1;
            if ((rdata !== exp_rdata) || (rvalid !== exp_rvalid) || (addr_err !== exp_addr_err)) begin
                fail_count = fail_count + 1;
                $display("[FAIL] %03d | %0s | rst=%b cs=%b we=%b re=%b addr=%0d be=%b | rd=0x%0h(exp 0x%0h) rv=%b(exp %b) err=%b(exp %b)",
                         total_tests, label, t_rst, t_cs, t_we, t_re, t_addr, t_be,
                         rdata, exp_rdata, rvalid, exp_rvalid, addr_err, exp_addr_err);
            end else begin
                pass_count = pass_count + 1;
            end
        end
    endtask

    task flush_pipeline;
        integer fc;
        begin
            for (fc = 0; fc < READ_LATENCY; fc = fc + 1) begin
                step_cycle(1'b0, 1'b0, 1'b0, 1'b0, {ADDR_WIDTH{1'b0}}, {DATA_WIDTH{1'b0}}, {BYTE_EN_W{1'b0}}, "Pipeline drain");
            end
        end
    endtask

    // ------------------------------------------------------------------------
    // Main Verification Sequence
    // ------------------------------------------------------------------------
    initial begin
        rst         = 1'b1;
        cs          = 1'b0;
        we          = 1'b0;
        re          = 1'b0;
        addr        = {ADDR_WIDTH{1'b0}};
        wdata       = {DATA_WIDTH{1'b0}};
        be          = {BYTE_EN_W{1'b0}};
        total_tests = 0;
        pass_count  = 0;
        fail_count  = 0;
        seed        = 32'h2026_1224 + DATA_WIDTH + READ_LATENCY;

        for (b = 0; b < (MEM_DEPTH * BYTE_EN_W); b = b + 1) begin
            ref_bytes[b] = 8'h00;
        end
        for (p = 0; p < READ_LATENCY; p = p + 1) begin
            ref_pipe_data[p]  = {DATA_WIDTH{1'b0}};
            ref_pipe_valid[p] = 1'b0;
        end
        ref_err = 1'b0;

        pat_a = make_pattern(8'h11);
        pat_b = make_pattern(8'hA0);
        pat_c = make_pattern(8'h55);

        // If testing INIT_FILE mode, preload matching expected values
        if (TEST_INIT_HEX != 0) begin
            // simulation/programs/sram_init_demo.hex (4 x 32-bit words)
            ref_bytes[0]  = 8'hEF; ref_bytes[1]  = 8'hBE; ref_bytes[2]  = 8'hAD; ref_bytes[3]  = 8'hDE;
            ref_bytes[4]  = 8'hBE; ref_bytes[5]  = 8'hBA; ref_bytes[6]  = 8'hFE; ref_bytes[7]  = 8'hCA;
            ref_bytes[8]  = 8'h78; ref_bytes[9]  = 8'h56; ref_bytes[10] = 8'h34; ref_bytes[11] = 8'h12;
            ref_bytes[12] = 8'h88; ref_bytes[13] = 8'h77; ref_bytes[14] = 8'h66; ref_bytes[15] = 8'h55;
        end

        $display("================================================================================");
        $display("  SRAM Model Unit Test | DATA=%0d ADDR=%0d DEPTH=%0d LAT=%0d INIT_TEST=%0d",
                 DATA_WIDTH, ADDR_WIDTH, MEM_DEPTH, READ_LATENCY, TEST_INIT_HEX);
        $display("================================================================================");

        // 1. Reset behavior
        step_cycle(1'b1, 1'b0, 1'b0, 1'b0, 0, 0, 0, "Initial sync reset");
        step_cycle(1'b1, 1'b1, 1'b1, 1'b0, 0, pat_a, {BYTE_EN_W{1'b1}}, "Reset blocks write");

        // 2. If INIT_FILE test mode, verify preloaded words immediately
        if (TEST_INIT_HEX != 0) begin
            for (k = 0; k < 4; k = k + 1) begin
                step_cycle(1'b0, 1'b1, 1'b0, 1'b1, k[ADDR_WIDTH-1:0], 0, 0, "INIT_FILE word read");
            end
            flush_pipeline;
            // Verify uninitialized word 4 defaults to 0
            step_cycle(1'b0, 1'b1, 1'b0, 1'b1, 4, 0, 0, "INIT_FILE uninit word=0");
            flush_pipeline;
        end

        // 3. Normal single write & read (verifies exact READ_LATENCY)
        step_cycle(1'b0, 1'b1, 1'b1, 1'b0, 0, pat_a, {BYTE_EN_W{1'b1}}, "Normal write addr 0");
        step_cycle(1'b0, 1'b1, 1'b0, 1'b1, 0, 0, 0, "Normal read addr 0");
        flush_pipeline;

        // 4. Consecutive writes (back-to-back, 1/cycle)
        for (k = 0; k < 6; k = k + 1) begin
            step_cycle(1'b0, 1'b1, 1'b1, 1'b0, k[ADDR_WIDTH-1:0], make_pattern(8'h20 + k[7:0]), {BYTE_EN_W{1'b1}}, "Consecutive write");
        end

        // 5. Consecutive reads (back-to-back pipelined streaming, 1/cycle)
        for (k = 0; k < 6; k = k + 1) begin
            step_cycle(1'b0, 1'b1, 1'b0, 1'b1, k[ADDR_WIDTH-1:0], 0, 0, "Consecutive read");
        end
        flush_pipeline;

        // 6. Byte-enable & partial-word writes (every single lane + no-op mask=0)
        step_cycle(1'b0, 1'b1, 1'b1, 1'b0, 1, {DATA_WIDTH{1'b0}}, {BYTE_EN_W{1'b1}}, "Clear word 1");
        for (lane = 0; lane < BYTE_EN_W; lane = lane + 1) begin
            r_be = {{(BYTE_EN_W-1){1'b0}}, 1'b1} << lane;
            step_cycle(1'b0, 1'b1, 1'b1, 1'b0, 1, make_pattern(8'hC0 + lane[7:0]), r_be, "Single-lane byte write");
            step_cycle(1'b0, 1'b1, 1'b0, 1'b1, 1, 0, 0, "Verify partial-word preserve");
            flush_pipeline;
        end
        // Zero strobe must perform no modification
        step_cycle(1'b0, 1'b1, 1'b1, 1'b0, 1, {DATA_WIDTH{1'b1}}, {BYTE_EN_W{1'b0}}, "Zero byte-enable no-op");
        step_cycle(1'b0, 1'b1, 1'b0, 1'b1, 1, 0, 0, "Verify zero-be preserved word");
        flush_pipeline;

        // 7. Boundary addresses (0, 1, MEM_DEPTH-2, MEM_DEPTH-1)
        step_cycle(1'b0, 1'b1, 1'b1, 1'b0, MEM_DEPTH - 2, pat_b, {BYTE_EN_W{1'b1}}, "Write boundary DEPTH-2");
        step_cycle(1'b0, 1'b1, 1'b1, 1'b0, MEM_DEPTH - 1, pat_c, {BYTE_EN_W{1'b1}}, "Write boundary DEPTH-1");
        step_cycle(1'b0, 1'b1, 1'b0, 1'b1, MEM_DEPTH - 2, 0, 0, "Read boundary DEPTH-2");
        step_cycle(1'b0, 1'b1, 1'b0, 1'b1, MEM_DEPTH - 1, 0, 0, "Read boundary DEPTH-1");
        flush_pipeline;

        // 8. Back-to-back write-then-read & read-then-write same address
        step_cycle(1'b0, 1'b1, 1'b1, 1'b0, 2, pat_b, {BYTE_EN_W{1'b1}}, "B2B RAW write addr 2");
        step_cycle(1'b0, 1'b1, 1'b0, 1'b1, 2, 0, 0, "B2B RAW read addr 2");
        step_cycle(1'b0, 1'b1, 1'b1, 1'b0, 2, pat_c, {BYTE_EN_W{1'b1}}, "B2B WAR overwrite addr 2");
        step_cycle(1'b0, 1'b1, 1'b0, 1'b1, 2, 0, 0, "B2B verify new addr 2");
        flush_pipeline;

        // 9. Simultaneous read/write conflict check (must assert addr_err, no write)
        step_cycle(1'b0, 1'b1, 1'b1, 1'b1, 2, {DATA_WIDTH{1'b1}}, {BYTE_EN_W{1'b1}}, "Conflict we&&re addr 2");
        step_cycle(1'b0, 1'b1, 1'b0, 1'b1, 2, 0, 0, "Conflict did not corrupt addr 2");
        flush_pipeline;

        // 10. Invalid out-of-range address tests (when MEM_DEPTH < 2**ADDR_WIDTH)
        if (MEM_DEPTH < (1 << ADDR_WIDTH)) begin
            step_cycle(1'b0, 1'b1, 1'b1, 1'b0, MEM_DEPTH, pat_a, {BYTE_EN_W{1'b1}}, "OOR write addr==MEM_DEPTH");
            step_cycle(1'b0, 1'b1, 1'b0, 1'b1, MEM_DEPTH, 0, 0, "OOR read addr==MEM_DEPTH");
            step_cycle(1'b0, 1'b1, 1'b1, 1'b0, (1 << ADDR_WIDTH) - 1, pat_b, {BYTE_EN_W{1'b1}}, "OOR write max addr");
            step_cycle(1'b0, 1'b1, 1'b0, 1'b1, (1 << ADDR_WIDTH) - 1, 0, 0, "OOR read max addr");
            // Confirm addr 0 was not aliased
            step_cycle(1'b0, 1'b1, 1'b0, 1'b1, 0, 0, 0, "No alias corruption addr 0");
            flush_pipeline;
        end

        // 11. Reset mid-read flushes output pipeline while PRESERVING memory array
        step_cycle(1'b0, 1'b1, 1'b0, 1'b1, 2, 0, 0, "Start read before reset");
        step_cycle(1'b1, 1'b0, 1'b0, 1'b0, 0, 0, 0, "Mid-read sync reset");
        step_cycle(1'b0, 1'b1, 1'b0, 1'b1, 2, 0, 0, "Verify mem preserved post-rst");
        flush_pipeline;

        // 12. Deterministic randomized stress sequence (50 cycles)
        for (k = 0; k < 50; k = k + 1) begin
            rng     = $random(seed);
            r_addr  = rng[ADDR_WIDTH-1:0];
            r_wdata = make_pattern(rng[15:8]) ^ {{(DATA_WIDTH-8){1'b0}}, k[7:0]};
            r_be    = rng[23:16];
            step_cycle(1'b0, rng[24], rng[25], rng[26], r_addr, r_wdata, r_be, "RAND SRAM op");
        end
        flush_pipeline;

        // 13. Final sweep reading back 10 low/boundary words
        for (k = 0; k < 6; k = k + 1) begin
            step_cycle(1'b0, 1'b1, 1'b0, 1'b1, k[ADDR_WIDTH-1:0], 0, 0, "Final sweep low");
        end
        step_cycle(1'b0, 1'b1, 1'b0, 1'b1, MEM_DEPTH - 2, 0, 0, "Final sweep DEPTH-2");
        step_cycle(1'b0, 1'b1, 1'b0, 1'b1, MEM_DEPTH - 1, 0, 0, "Final sweep DEPTH-1");
        flush_pipeline;

        // --------------------------------------------------------------------
        // Summary
        // --------------------------------------------------------------------
        $display("  SUMMARY | DATA=%0d ADDR=%0d DEPTH=%0d LAT=%0d | Total=%0d Passed=%0d Failed=%0d | %0s",
                 DATA_WIDTH, ADDR_WIDTH, MEM_DEPTH, READ_LATENCY,
                 total_tests, pass_count, fail_count,
                 (fail_count == 0) ? "PASS" : "FAIL");
        $display("================================================================================");

        if (fail_count != 0) begin
            $fatal(1, "SRAM MODEL VERIFICATION FAILED (%0d failures)", fail_count);
        end
        $finish;
    end

endmodule
