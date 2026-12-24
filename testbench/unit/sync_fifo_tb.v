// ============================================================================
// Testbench:   sync_fifo_tb
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 3 — Synchronous FIFO Unit Verification
// Description: Self-checking, parameterizable unit testbench for sync_fifo.v
//              using an independent golden reference queue. Verifies reset,
//              single/sequential R/W, full/empty boundaries, almost-full and
//              almost-empty thresholds, overflow/underflow rejection, pointer
//              wrap-around, simultaneous R/W (empty, partial, full), and
//              reproducible randomized operations.
// ============================================================================

`timescale 1ns/1ps

module sync_fifo_tb;

    // ------------------------------------------------------------------------
    // Configurable Parameters (override via iverilog -P flags)
    // ------------------------------------------------------------------------
    parameter integer DATA_WIDTH             = 32;
    parameter integer FIFO_DEPTH             = 16;
    parameter integer ALMOST_FULL_THRESHOLD  = FIFO_DEPTH - 2;
    parameter integer ALMOST_EMPTY_THRESHOLD = 2;

    function integer clog2;
        input integer value;
        integer v;
        begin
            v = value - 1;
            for (clog2 = 0; v > 0; clog2 = clog2 + 1) begin
                v = v >> 1;
            end
        end
    endfunction

    localparam integer PTR_WIDTH = (FIFO_DEPTH <= 2) ? 1 : clog2(FIFO_DEPTH);

    // ------------------------------------------------------------------------
    // DUT Signals
    // ------------------------------------------------------------------------
    reg                   clk;
    reg                   rst;
    reg                   wr_en;
    reg  [DATA_WIDTH-1:0] wr_data;
    reg                   rd_en;
    wire [DATA_WIDTH-1:0] rd_data;
    wire                  full;
    wire                  empty;
    wire                  almost_full;
    wire                  almost_empty;
    wire                  overflow;
    wire                  underflow;
    wire [PTR_WIDTH:0]    occupancy;

    // ------------------------------------------------------------------------
    // Independent Reference Queue Model
    // ------------------------------------------------------------------------
    localparam integer REF_Q_CAP = 2048;
    reg [DATA_WIDTH-1:0] ref_q [0:REF_Q_CAP-1];
    integer              ref_head;
    integer              ref_tail;
    integer              ref_count;
    reg [DATA_WIDTH-1:0] ref_rd_data;
    reg                  ref_ovf;
    reg                  ref_unf;

    reg [DATA_WIDTH-1:0] exp_rd_data;
    reg                  exp_full;
    reg                  exp_empty;
    reg                  exp_afull;
    reg                  exp_aempty;
    reg                  exp_ovf;
    reg                  exp_unf;
    reg [PTR_WIDTH:0]    exp_occ;

    // ------------------------------------------------------------------------
    // Verification Scoreboard Counters
    // ------------------------------------------------------------------------
    integer      total_tests;
    integer      pass_count;
    integer      fail_count;
    integer      seed;
    integer      k;
    integer      val_seq;
    reg [31:0]   rng;
    reg [1023:0] vcd_path;

    // ------------------------------------------------------------------------
    // Instantiate Device Under Test (DUT)
    // ------------------------------------------------------------------------
    sync_fifo #(
        .DATA_WIDTH             (DATA_WIDTH),
        .FIFO_DEPTH             (FIFO_DEPTH),
        .ALMOST_FULL_THRESHOLD  (ALMOST_FULL_THRESHOLD),
        .ALMOST_EMPTY_THRESHOLD (ALMOST_EMPTY_THRESHOLD)
    ) dut (
        .clk          (clk),
        .rst          (rst),
        .wr_en        (wr_en),
        .wr_data      (wr_data),
        .rd_en        (rd_en),
        .rd_data      (rd_data),
        .full         (full),
        .empty        (empty),
        .almost_full  (almost_full),
        .almost_empty (almost_empty),
        .overflow     (overflow),
        .underflow    (underflow),
        .occupancy    (occupancy)
    );

    // ------------------------------------------------------------------------
    // Clock Generator: 10 ns period (100 MHz)
    // ------------------------------------------------------------------------
    initial clk = 1'b0;
    always #5 clk = ~clk;

    // ------------------------------------------------------------------------
    // VCD Waveform Dump (supports +VCD=<path>)
    // ------------------------------------------------------------------------
    initial begin
        if (!$value$plusargs("VCD=%s", vcd_path)) begin
            vcd_path = "simulation/waveforms/sync_fifo_default.vcd";
        end
        $dumpfile(vcd_path);
        $dumpvars(0, sync_fifo_tb);
    end

    // ------------------------------------------------------------------------
    // Helper: Unique Pattern Scaled to DATA_WIDTH
    // ------------------------------------------------------------------------
    function [DATA_WIDTH-1:0] make_word;
        input integer tag;
        integer b;
        begin
            make_word = {DATA_WIDTH{1'b0}};
            for (b = 0; b < (DATA_WIDTH / 8); b = b + 1) begin
                make_word[b*8 +: 8] = (tag[7:0] ^ (b[7:0] * 8'h37)) + b[7:0];
            end
        end
    endfunction

    // ------------------------------------------------------------------------
    // Cycle-Accurate Step & Strict Self-Check Task (uses !== for X/Z detection)
    // ------------------------------------------------------------------------
    task step_fifo;
        input                  t_rst;
        input                  t_wr_en;
        input [DATA_WIDTH-1:0] t_wr_data;
        input                  t_rd_en;
        input [319:0]          label;
        reg                    w_ok;
        reg                    r_ok;
        begin
            @(negedge clk);
            rst     = t_rst;
            wr_en   = t_wr_en;
            wr_data = t_wr_data;
            rd_en   = t_rd_en;

            @(posedge clk);
            // Update independent reference queue
            if (t_rst) begin
                ref_head    = 0;
                ref_tail    = 0;
                ref_count   = 0;
                ref_rd_data = {DATA_WIDTH{1'b0}};
                ref_ovf     = 1'b0;
                ref_unf     = 1'b0;
            end else begin
                w_ok    = t_wr_en && (ref_count < FIFO_DEPTH);
                r_ok    = t_rd_en && (ref_count > 0);
                ref_ovf = t_wr_en && (ref_count == FIFO_DEPTH);
                ref_unf = t_rd_en && (ref_count == 0);

                if (r_ok) begin
                    ref_rd_data = ref_q[ref_head];
                    ref_head    = (ref_head + 1) % REF_Q_CAP;
                end
                if (w_ok) begin
                    ref_q[ref_tail] = t_wr_data;
                    ref_tail        = (ref_tail + 1) % REF_Q_CAP;
                end
                if (w_ok && !r_ok)      ref_count = ref_count + 1;
                else if (!w_ok && r_ok) ref_count = ref_count - 1;
            end

            exp_rd_data = ref_rd_data;
            exp_occ     = ref_count[PTR_WIDTH:0];
            exp_full    = (ref_count == FIFO_DEPTH);
            exp_empty   = (ref_count == 0);
            exp_afull   = (ref_count >= ALMOST_FULL_THRESHOLD);
            exp_aempty  = (ref_count <= ALMOST_EMPTY_THRESHOLD);
            exp_ovf     = ref_ovf;
            exp_unf     = ref_unf;

            #1; // Wait for nonblocking updates to settle

            total_tests = total_tests + 1;
            if ((rd_data      !== exp_rd_data) ||
                (occupancy    !== exp_occ)     ||
                (full         !== exp_full)    ||
                (empty        !== exp_empty)   ||
                (almost_full  !== exp_afull)   ||
                (almost_empty !== exp_aempty)  ||
                (overflow     !== exp_ovf)     ||
                (underflow    !== exp_unf)) begin
                fail_count = fail_count + 1;
                $display("[FAIL] %03d | %0s | rst=%b wr=%b rd=%b | occ=%0d(exp %0d) F=%b(%b) E=%b(%b) AF=%b(%b) AE=%b(%b) OVF=%b(%b) UNF=%b(%b) rd_d=0x%0h(exp 0x%0h)",
                         total_tests, label, t_rst, t_wr_en, t_rd_en,
                         occupancy, exp_occ, full, exp_full, empty, exp_empty,
                         almost_full, exp_afull, almost_empty, exp_aempty,
                         overflow, exp_ovf, underflow, exp_unf, rd_data, exp_rd_data);
            end else begin
                pass_count = pass_count + 1;
            end

            // Extra invariant check: occupancy never exceeds legal bounds
            if ((occupancy > FIFO_DEPTH) && (fail_count == 0)) begin
                fail_count = fail_count + 1;
                $display("[FAIL] Occupancy out of range: %0d > %0d", occupancy, FIFO_DEPTH);
            end
        end
    endtask

    // ------------------------------------------------------------------------
    // Main Verification Sequence
    // ------------------------------------------------------------------------
    initial begin
        rst         = 1'b1;
        wr_en       = 1'b0;
        wr_data     = {DATA_WIDTH{1'b0}};
        rd_en       = 1'b0;
        ref_head    = 0;
        ref_tail    = 0;
        ref_count   = 0;
        ref_rd_data = {DATA_WIDTH{1'b0}};
        ref_ovf     = 1'b0;
        ref_unf     = 1'b0;
        total_tests = 0;
        pass_count  = 0;
        fail_count  = 0;
        val_seq     = 1;
        seed        = 32'h2026_1225 + DATA_WIDTH + FIFO_DEPTH;

        $display("================================================================================");
        $display("  Sync FIFO Unit Test | DATA=%0d DEPTH=%0d AF=%0d AE=%0d",
                 DATA_WIDTH, FIFO_DEPTH, ALMOST_FULL_THRESHOLD, ALMOST_EMPTY_THRESHOLD);
        $display("================================================================================");

        // 1. Reset tests (including active wr_en/rd_en during reset)
        step_fifo(1'b1, 1'b0, 0, 1'b0, "Initial sync reset");
        step_fifo(1'b1, 1'b1, make_word(99), 1'b1, "Reset ignores wr/rd");

        // 2. Underflow on empty FIFO
        step_fifo(1'b0, 1'b0, 0, 1'b1, "Underflow on empty");
        step_fifo(1'b0, 1'b0, 0, 1'b0, "Underflow pulse clears");

        // 3. Simultaneous R/W while EMPTY (write succeeds, read rejected -> underflow)
        step_fifo(1'b0, 1'b1, make_word(val_seq), 1'b1, "Simul R/W while empty");
        val_seq = val_seq + 1;

        // 4. Single read back (verifies 1-cycle synchronous rd_data)
        step_fifo(1'b0, 1'b0, 0, 1'b1, "Read single word -> empty");

        // 5. Fill completely (checks AE, AF, and FULL threshold transitions)
        for (k = 0; k < FIFO_DEPTH; k = k + 1) begin
            step_fifo(1'b0, 1'b1, make_word(val_seq), 1'b0, "Fill FIFO to full");
            val_seq = val_seq + 1;
        end

        // 6. Overflow attempt while FULL (write rejected, no overwrite)
        step_fifo(1'b0, 1'b1, make_word(250), 1'b0, "Overflow on full");
        step_fifo(1'b0, 1'b0, 0, 1'b0, "Overflow pulse clears");

        // 7. Simultaneous R/W while FULL (read succeeds, write rejected -> overflow)
        step_fifo(1'b0, 1'b1, make_word(251), 1'b1, "Simul R/W while full");

        // 8. Drain remaining words down to EMPTY (checks exact ordering)
        for (k = 0; k < FIFO_DEPTH - 1; k = k + 1) begin
            step_fifo(1'b0, 1'b0, 0, 1'b1, "Drain FIFO to empty");
        end

        // 9. Extra underflow after drain
        step_fifo(1'b0, 1'b0, 0, 1'b1, "Post-drain underflow");

        // 10. Simultaneous R/W in partial state + multi-wrap-around streaming
        step_fifo(1'b0, 1'b1, make_word(val_seq), 1'b0, "Prime wrap word 1");
        val_seq = val_seq + 1;
        step_fifo(1'b0, 1'b1, make_word(val_seq), 1'b0, "Prime wrap word 2");
        val_seq = val_seq + 1;

        for (k = 0; k < (FIFO_DEPTH * 3); k = k + 1) begin
            step_fifo(1'b0, 1'b1, make_word(val_seq), 1'b1, "Simul R/W wrap stream");
            val_seq = val_seq + 1;
        end

        // Drain 2 primed words
        step_fifo(1'b0, 1'b0, 0, 1'b1, "Drain wrap remainder 1");
        step_fifo(1'b0, 1'b0, 0, 1'b1, "Drain wrap remainder 2");

        // 11. Reproducible randomized operations (120 cycles)
        for (k = 0; k < 120; k = k + 1) begin
            rng = $random(seed);
            step_fifo(1'b0, rng[0], make_word(val_seq), rng[1], "RAND FIFO op");
            if (rng[0]) val_seq = val_seq + 1;
        end

        // 12. Complete drain verifying every remaining word matches ref_q
        while (ref_count > 0) begin
            step_fifo(1'b0, 1'b0, 0, 1'b1, "Final ordered drain");
        end

        // 13. Mid-stream reset clears occupancy and flags cleanly
        step_fifo(1'b0, 1'b1, make_word(123), 1'b0, "Pre-reset write");
        step_fifo(1'b1, 1'b0, 0, 1'b0, "Final sync reset");

        // --------------------------------------------------------------------
        // Summary
        // --------------------------------------------------------------------
        $display("  SUMMARY | DATA=%0d DEPTH=%0d AF=%0d AE=%0d | Total=%0d Passed=%0d Failed=%0d | %0s",
                 DATA_WIDTH, FIFO_DEPTH, ALMOST_FULL_THRESHOLD, ALMOST_EMPTY_THRESHOLD,
                 total_tests, pass_count, fail_count,
                 (fail_count == 0) ? "PASS" : "FAIL");
        $display("================================================================================");

        if (fail_count != 0) begin
            $fatal(1, "SYNC FIFO VERIFICATION FAILED (%0d failures)", fail_count);
        end
        $finish;
    end

endmodule
