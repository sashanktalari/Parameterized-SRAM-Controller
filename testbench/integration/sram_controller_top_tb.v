// ============================================================================
// Testbench:   sram_controller_top_tb
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 6 — Complete RTL Integration Testbench
// Description: Instantiates the ACTUAL synthesizable sram_controller_top and
//              the ACTUAL Stage 2 sram_model (connected externally). Verifies
//              single- and multi-beat bursts (1, 2, 4, 8, 16), sequential
//              addresses, byte-strobe partial writes, simultaneous command +
//              write-data activity, write FIFO backpressure, read FIFO
//              backpressure (AXI-style valid/ready), invalid address, boundary
//              violation, invalid burst length, error recovery, reset during
//              active transaction (verifying SRAM retention), consecutive
//              bursts, and full data integrity against an independent byte-
//              array golden reference model.
// ============================================================================

`timescale 1ns/1ps

module sram_controller_top_tb;

    // ------------------------------------------------------------------------
    // Configurable Parameters (override via iverilog -P flags)
    // ------------------------------------------------------------------------
    parameter integer DATA_WIDTH    = 32;
    parameter integer ADDR_WIDTH    = 8;
    parameter integer MEM_DEPTH     = 256;
    parameter integer READ_LATENCY  = 1;
    parameter integer FIFO_DEPTH    = 8;
    parameter integer MAX_BURST_LEN = 16;
    parameter integer BURST_LEN_W   = 5;  // Wider than 4 to test ERR_BURST_LEN
    parameter integer ARB_MODE      = 0;

    localparam integer BYTE_EN_W = DATA_WIDTH / 8;
    localparam integer AF_THRESH = FIFO_DEPTH - 2;
    localparam integer AE_THRESH = (FIFO_DEPTH >= 4) ? 2 : 1;

    localparam [2:0] ERR_ADDR_OOR       = 3'b001;
    localparam [2:0] ERR_BURST_BOUNDARY = 3'b010;
    localparam [2:0] ERR_BURST_LEN      = 3'b011;

    // ------------------------------------------------------------------------
    // Top-Level Controller & External SRAM Signals
    // ------------------------------------------------------------------------
    reg                    clk;
    reg                    rst;

    reg                    cmd_valid;
    wire                   cmd_ready;
    reg                    cmd_is_write;
    reg  [ADDR_WIDTH-1:0]  cmd_addr;
    reg  [BURST_LEN_W-1:0] cmd_len;

    reg                    wr_data_valid;
    wire                   wr_data_ready;
    reg  [DATA_WIDTH-1:0]  wr_data;
    reg  [BYTE_EN_W-1:0]   wr_strb;

    wire                   rd_data_valid;
    reg                    rd_data_ready;
    wire [DATA_WIDTH-1:0]  rd_data;

    wire                   busy, burst_done, burst_error, last_beat;
    wire [2:0]             error_code, fsm_state, burst_state;
    wire [ADDR_WIDTH-1:0]  curr_addr;
    wire [BURST_LEN_W:0]   beats_remaining, beats_completed;

    wire                   wr_fifo_full, wr_fifo_empty, wr_fifo_af, wr_fifo_ae, wr_fifo_ovf, wr_fifo_unf;
    wire                   rd_fifo_full, rd_fifo_empty, rd_fifo_af, rd_fifo_ae, rd_fifo_ovf, rd_fifo_unf;

    wire                   sram_cs, sram_we, sram_re;
    wire [ADDR_WIDTH-1:0]  sram_addr;
    wire [DATA_WIDTH-1:0]  sram_wdata;
    wire [BYTE_EN_W-1:0]   sram_be;
    wire [DATA_WIDTH-1:0]  sram_rdata;
    wire                   sram_rvalid;
    wire                   sram_addr_err;

    // ------------------------------------------------------------------------
    // Independent Byte-Array Golden Reference Memory & Scoreboard
    // ------------------------------------------------------------------------
    reg [7:0]    ref_bytes [0:(MEM_DEPTH * BYTE_EN_W) - 1];
    integer      total_tests, pass_count, fail_count;
    integer      k, b;
    reg [1023:0] vcd_path;

    // ------------------------------------------------------------------------
    // Actual Synthesizable Top-Level Controller
    // ------------------------------------------------------------------------
    sram_controller_top #(
        .DATA_WIDTH             (DATA_WIDTH),
        .ADDR_WIDTH             (ADDR_WIDTH),
        .MEM_DEPTH              (MEM_DEPTH),
        .READ_LATENCY           (READ_LATENCY),
        .FIFO_DEPTH             (FIFO_DEPTH),
        .ALMOST_FULL_THRESHOLD  (AF_THRESH),
        .ALMOST_EMPTY_THRESHOLD (AE_THRESH),
        .MAX_BURST_LEN          (MAX_BURST_LEN),
        .BURST_LEN_W            (BURST_LEN_W),
        .ARB_MODE               (ARB_MODE)
    ) dut (
        .clk                  (clk),
        .rst                  (rst),
        .cmd_valid            (cmd_valid),
        .cmd_ready            (cmd_ready),
        .cmd_is_write         (cmd_is_write),
        .cmd_addr             (cmd_addr),
        .cmd_len              (cmd_len),
        .wr_data_valid        (wr_data_valid),
        .wr_data_ready        (wr_data_ready),
        .wr_data              (wr_data),
        .wr_strb              (wr_strb),
        .rd_data_valid        (rd_data_valid),
        .rd_data_ready        (rd_data_ready),
        .rd_data              (rd_data),
        .busy                 (busy),
        .burst_done           (burst_done),
        .burst_error          (burst_error),
        .error_code           (error_code),
        .curr_addr            (curr_addr),
        .beats_remaining      (beats_remaining),
        .beats_completed      (beats_completed),
        .last_beat            (last_beat),
        .fsm_state            (fsm_state),
        .burst_state          (burst_state),
        .wr_fifo_full         (wr_fifo_full),
        .wr_fifo_empty        (wr_fifo_empty),
        .wr_fifo_almost_full  (wr_fifo_af),
        .wr_fifo_almost_empty (wr_fifo_ae),
        .wr_fifo_overflow     (wr_fifo_ovf),
        .wr_fifo_underflow    (wr_fifo_unf),
        .rd_fifo_full         (rd_fifo_full),
        .rd_fifo_empty        (rd_fifo_empty),
        .rd_fifo_almost_full  (rd_fifo_af),
        .rd_fifo_almost_empty (rd_fifo_ae),
        .rd_fifo_overflow     (rd_fifo_ovf),
        .rd_fifo_underflow    (rd_fifo_unf),
        .sram_cs              (sram_cs),
        .sram_we              (sram_we),
        .sram_re              (sram_re),
        .sram_addr            (sram_addr),
        .sram_wdata           (sram_wdata),
        .sram_be              (sram_be),
        .sram_rdata           (sram_rdata),
        .sram_rvalid          (sram_rvalid),
        .sram_addr_err        (sram_addr_err)
    );

    // ------------------------------------------------------------------------
    // External Stage 2 SRAM Model (NOT inside sram_controller_top)
    // ------------------------------------------------------------------------
    sram_model #(
        .DATA_WIDTH   (DATA_WIDTH),
        .ADDR_WIDTH   (ADDR_WIDTH),
        .MEM_DEPTH    (MEM_DEPTH),
        .READ_LATENCY (READ_LATENCY),
        .INIT_FILE    (""),
        .INIT_ZERO    (1)
    ) u_sram (
        .clk      (clk),
        .rst      (rst),
        .cs       (sram_cs),
        .we       (sram_we),
        .re       (sram_re),
        .addr     (sram_addr),
        .wdata    (sram_wdata),
        .be       (sram_be),
        .rdata    (sram_rdata),
        .rvalid   (sram_rvalid),
        .addr_err (sram_addr_err)
    );

    // ------------------------------------------------------------------------
    // Clock Generator & VCD Dump
    // ------------------------------------------------------------------------
    initial clk = 1'b0;
    always #5 clk = ~clk;

    initial begin
        if (!$value$plusargs("VCD=%s", vcd_path)) begin
            vcd_path = "simulation/waveforms/sram_controller_top_default.vcd";
        end
        $dumpfile(vcd_path);
        $dumpvars(0, sram_controller_top_tb);
    end

    // Protocol invariant assertions
    always @(posedge clk) begin
        if (!rst) begin
            if (sram_we && sram_re) begin
                fail_count = fail_count + 1;
                $display("[ASSERT_FAIL] Simultaneous sram_we and sram_re!");
            end
            if (burst_done && burst_error) begin
                fail_count = fail_count + 1;
                $display("[ASSERT_FAIL] Simultaneous burst_done and burst_error!");
            end
            if (wr_fifo_ovf || wr_fifo_unf || rd_fifo_ovf || rd_fifo_unf) begin
                fail_count = fail_count + 1;
                $display("[ASSERT_FAIL] Unexpected FIFO overflow/underflow!");
            end
        end
    end

    // ------------------------------------------------------------------------
    // Helpers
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

    function [DATA_WIDTH-1:0] make_data;
        input integer tag;
        integer mb;
        begin
            make_data = {DATA_WIDTH{1'b0}};
            for (mb = 0; mb < BYTE_EN_W; mb = mb + 1) begin
                make_data[mb*8 +: 8] = (tag[7:0] ^ (mb[7:0] * 8'h2B)) + mb[7:0];
            end
        end
    endfunction

    task check_val;
        input [DATA_WIDTH-1:0] act;
        input [DATA_WIDTH-1:0] exp;
        input [319:0]          label;
        begin
            total_tests = total_tests + 1;
            if (act !== exp) begin
                fail_count = fail_count + 1;
                $display("[FAIL] %03d | %0s | act=0x%0h exp=0x%0h", total_tests, label, act, exp);
            end else begin
                pass_count = pass_count + 1;
            end
        end
    endtask

    task check_bit;
        input         act;
        input         exp;
        input [319:0] label;
        begin
            total_tests = total_tests + 1;
            if (act !== exp) begin
                fail_count = fail_count + 1;
                $display("[FAIL] %03d | %0s | act=%b exp=%b", total_tests, label, act, exp);
            end else begin
                pass_count = pass_count + 1;
            end
        end
    endtask

    task check_code;
        input [2:0]   act;
        input [2:0]   exp;
        input [319:0] label;
        begin
            total_tests = total_tests + 1;
            if (act !== exp) begin
                fail_count = fail_count + 1;
                $display("[FAIL] %03d | %0s | act=%b exp=%b", total_tests, label, act, exp);
            end else begin
                pass_count = pass_count + 1;
            end
        end
    endtask

    task do_reset;
        begin
            @(negedge clk);
            rst           = 1'b1;
            cmd_valid     = 1'b0;
            wr_data_valid = 1'b0;
            rd_data_ready = 1'b0;
            @(posedge clk); #1;
            @(posedge clk); #1;
            @(negedge clk);
            rst = 1'b0;
            #1;
        end
    endtask

    // Write burst with optional simultaneous cmd_valid + first wr_data_valid
    task run_write_burst;
        input [ADDR_WIDTH-1:0]  base_addr;
        input [BURST_LEN_W-1:0] len_enc;
        input integer           data_seed;
        input [BYTE_EN_W-1:0]   strb_mask;
        input                   simul_cmd_data;
        integer total_beats;
        integer sent;
        integer wait_cnt;
        integer sb;
        reg [DATA_WIDTH-1:0] wword;
        begin
            total_beats = len_enc + 1;
            sent        = 0;
            wait_cnt    = 0;

            @(negedge clk);
            cmd_valid    = 1'b1;
            cmd_is_write = 1'b1;
            cmd_addr     = base_addr;
            cmd_len      = len_enc;

            if (simul_cmd_data) begin
                wword         = make_data(data_seed);
                wr_data_valid = 1'b1;
                wr_data       = wword;
                wr_strb       = strb_mask;
            end

            @(posedge clk); #1;
            if (simul_cmd_data && wr_data_ready) begin
                for (sb = 0; sb < BYTE_EN_W; sb = sb + 1) begin
                    if (strb_mask[sb]) ref_bytes[base_addr*BYTE_EN_W + sb] = wword[sb*8 +: 8];
                end
                sent = 1;
            end
            @(negedge clk);
            cmd_valid     = 1'b0;
            wr_data_valid = 1'b0;

            while (!burst_done && !burst_error && wait_cnt < 400) begin
                if (sent < total_beats) begin
                    wword         = make_data(data_seed + sent);
                    wr_data_valid = 1'b1;
                    wr_data       = wword;
                    wr_strb       = strb_mask;
                    @(posedge clk); #1;
                    if (wr_data_ready) begin
                        for (sb = 0; sb < BYTE_EN_W; sb = sb + 1) begin
                            if (strb_mask[sb]) ref_bytes[(base_addr + sent)*BYTE_EN_W + sb] = wword[sb*8 +: 8];
                        end
                        sent = sent + 1;
                    end
                    @(negedge clk);
                    wr_data_valid = 1'b0;
                end else begin
                    @(posedge clk); #1;
                    @(negedge clk);
                end
                wait_cnt = wait_cnt + 1;
            end

            check_bit(burst_done,  1'b1, "WR burst_done");
            check_bit(burst_error, 1'b0, "WR no error");
            check_val(beats_completed, total_beats, "WR beats_completed");
            @(posedge clk); #1;
        end
    endtask

    // Read burst using standard AXI-style rd_data_valid / rd_data_ready
    task run_read_burst;
        input [ADDR_WIDTH-1:0]  base_addr;
        input [BURST_LEN_W-1:0] len_enc;
        input integer           bp_period; // 0 = always ready, >0 = toggle ready
        integer total_beats;
        integer recvd;
        integer wait_cnt;
        begin
            total_beats = len_enc + 1;
            recvd       = 0;
            wait_cnt    = 0;

            @(negedge clk);
            cmd_valid     = 1'b1;
            cmd_is_write  = 1'b0;
            cmd_addr      = base_addr;
            cmd_len       = len_enc;
            rd_data_ready = 1'b0;
            @(posedge clk); #1;
            @(negedge clk);
            cmd_valid     = 1'b0;

            while (((recvd < total_beats) || busy) && !burst_error && wait_cnt < 500) begin
                if (bp_period == 0) begin
                    rd_data_ready = 1'b1;
                end else begin
                    rd_data_ready = ((wait_cnt % bp_period) == 0);
                end
                @(posedge clk);
                if (rd_data_valid && rd_data_ready) begin
                    check_val(rd_data, get_ref_word(base_addr + recvd), "RD AXI beat match");
                    recvd = recvd + 1;
                end
                #1;
                @(negedge clk);
                wait_cnt = wait_cnt + 1;
            end

            rd_data_ready = 1'b0;
            check_bit(burst_error, 1'b0, "RD no error");
            check_val(recvd, total_beats, "RD exact beat count");
            check_bit(rd_data_valid, 1'b0, "RD valid deasserted after drain");
        end
    endtask

    task run_expect_error;
        input                   is_wr;
        input [ADDR_WIDTH-1:0]  base_addr;
        input [BURST_LEN_W-1:0] len_enc;
        input [2:0]             exp_err;
        input [319:0]           label;
        integer wait_cnt;
        begin
            @(negedge clk);
            cmd_valid    = 1'b1;
            cmd_is_write = is_wr;
            cmd_addr     = base_addr;
            cmd_len      = len_enc;
            @(posedge clk); #1;
            @(negedge clk);
            cmd_valid    = 1'b0;
            wait_cnt     = 0;
            while (!burst_error && !burst_done && wait_cnt < 20) begin
                @(posedge clk); #1;
                wait_cnt = wait_cnt + 1;
            end
            check_bit (burst_error, 1'b1,    label);
            check_code(error_code,  exp_err, "Expected error_code");
            check_bit (burst_done,  1'b0,    "No burst_done on err");
            @(posedge clk); #1;
            check_bit (burst_error, 1'b0,    "error pulse auto-clears");
            check_bit (cmd_ready,   1'b1,    "Recovers to cmd_ready=1");
        end
    endtask

    // ------------------------------------------------------------------------
    // Main Integration Test Sequence
    // ------------------------------------------------------------------------
    integer seen_wr_bp;

    initial begin
        rst           = 1'b1;
        cmd_valid     = 1'b0;
        cmd_is_write  = 1'b0;
        cmd_addr      = 0;
        cmd_len       = 0;
        wr_data_valid = 1'b0;
        wr_data       = 0;
        wr_strb       = 0;
        rd_data_ready = 1'b0;
        total_tests   = 0;
        pass_count    = 0;
        fail_count    = 0;
        seen_wr_bp    = 0;

        for (b = 0; b < (MEM_DEPTH * BYTE_EN_W); b = b + 1) ref_bytes[b] = 8'h00;

        $display("================================================================================");
        $display("  TOP-LEVEL INTEGRATION | DATA=%0d DEPTH=%0d LAT=%0d FIFO=%0d",
                 DATA_WIDTH, MEM_DEPTH, READ_LATENCY, FIFO_DEPTH);
        $display("================================================================================");

        do_reset;
        check_bit(cmd_ready,     1'b1, "Post-reset cmd_ready=1");
        check_bit(busy,          1'b0, "Post-reset busy=0");
        check_bit(rd_data_valid, 1'b0, "Post-reset rd_data_valid=0");

        // 1. Single-beat write & read
        run_write_burst(0, 0, 1, {BYTE_EN_W{1'b1}}, 1'b0);
        run_read_burst (0, 0, 0);

        // 2-3. Burst lengths 2, 4, 8, 16 (with simultaneous cmd + wr_data on len=4 & 16!)
        run_write_burst(2,  1,  10, {BYTE_EN_W{1'b1}}, 1'b0);
        run_read_burst (2,  1,  0);

        run_write_burst(4,  3,  20, {BYTE_EN_W{1'b1}}, 1'b1); // simultaneous cmd + beat 0!
        run_read_burst (4,  3,  0);

        run_write_burst(8,  7,  40, {BYTE_EN_W{1'b1}}, 1'b0);
        run_read_burst (8,  7,  0);

        run_write_burst(16, 15, 60, {BYTE_EN_W{1'b1}}, 1'b1); // simultaneous cmd + beat 0!
        run_read_burst (16, 15, 0);

        // 5. Byte-strobe partial writes (preserve other bytes)
        run_write_burst(16, 3, 100, {{(BYTE_EN_W-1){1'b0}}, 1'b1}, 1'b0);
        run_read_burst (16, 3, 0);

        // 7. Read FIFO backpressure (host asserts rd_data_ready only 1 of every 4 cycles!)
        run_read_burst(16, 15, 4);

        // 8. Write FIFO backpressure (preload until wr_fifo_full -> wr_data_ready==0)
        for (k = 0; k < FIFO_DEPTH; k = k + 1) begin
            @(negedge clk);
            wr_data_valid = 1'b1;
            wr_data       = make_data(150 + k);
            wr_strb       = {BYTE_EN_W{1'b1}};
            @(posedge clk); #1;
        end
        @(negedge clk);
        wr_data_valid = 1'b0;
        check_bit(wr_fifo_full,  1'b1, "WR FIFO filled completely");
        check_bit(wr_data_ready, 1'b0, "WR backpressure wr_data_ready=0");
        // Drain preloaded beats via a burst write command (no extra pushes)
        for (k = 0; k < FIFO_DEPTH; k = k + 1) begin
            for (b = 0; b < BYTE_EN_W; b = b + 1) begin
                ref_bytes[(32 + k)*BYTE_EN_W + b] = make_data(150 + k) >> (b * 8);
            end
        end
        @(negedge clk);
        cmd_valid    = 1'b1;
        cmd_is_write = 1'b1;
        cmd_addr     = 32;
        cmd_len      = FIFO_DEPTH - 1;
        @(posedge clk); #1;
        @(negedge clk);
        cmd_valid    = 1'b0;
        k = 0;
        while (!burst_done && !burst_error && k < 400) begin
            @(posedge clk); #1;
            k = k + 1;
        end
        check_bit(burst_done,    1'b1, "Preloaded WR burst done");
        check_bit(wr_fifo_empty, 1'b1, "WR FIFO drained empty");
        @(posedge clk); #1;
        run_read_burst(32, FIFO_DEPTH - 1, 0);

        // 9-10. Invalid address, burst boundary violation, and invalid burst length
        run_expect_error(1'b1, MEM_DEPTH - 2, 3, ERR_BURST_BOUNDARY, "Boundary violation WR");
        run_expect_error(1'b0, MEM_DEPTH - 2, 3, ERR_BURST_BOUNDARY, "Boundary violation RD");
        if (MEM_DEPTH < (1 << ADDR_WIDTH)) begin
            run_expect_error(1'b1, MEM_DEPTH, 0, ERR_ADDR_OOR, "Invalid addr WR");
            run_expect_error(1'b0, MEM_DEPTH, 0, ERR_ADDR_OOR, "Invalid addr RD");
        end
        run_expect_error(1'b1, 0, MAX_BURST_LEN, ERR_BURST_LEN, "Invalid burst length WR");

        // 12. Error recovery followed by valid transaction
        run_write_burst(MEM_DEPTH - 4, 3, 210, {BYTE_EN_W{1'b1}}, 1'b0);
        run_read_burst (MEM_DEPTH - 4, 3, 0);

        // 13. Consecutive bursts back-to-back
        run_write_burst(0, 3, 220, {BYTE_EN_W{1'b1}}, 1'b0);
        run_write_burst(4, 3, 230, {BYTE_EN_W{1'b1}}, 1'b0);
        run_read_burst (0, 7, 0);

        // 11. Reset during active read transaction (verifies FIFOs clear AND SRAM preserved!)
        @(negedge clk);
        cmd_valid    = 1'b1;
        cmd_is_write = 1'b0;
        cmd_addr     = 0;
        cmd_len      = 7;
        rd_data_ready = 1'b0; // leave returned data inside RD FIFO!
        @(posedge clk); #1;
        @(negedge clk);
        cmd_valid    = 1'b0;
        repeat (6) @(posedge clk);
        #1;
        check_bit(busy, 1'b1, "Active burst busy before reset");
        do_reset;
        check_bit(busy,          1'b0, "Post-reset busy=0");
        check_bit(rd_fifo_empty, 1'b1, "Post-reset RD FIFO flushed");
        check_bit(rd_data_valid, 1'b0, "Post-reset rd_data_valid=0");
        // Verify committed SRAM data survived controller reset!
        run_read_burst(0, 7, 0);

        $display("  SUMMARY | DATA=%0d DEPTH=%0d LAT=%0d FIFO=%0d | Total=%0d Passed=%0d Failed=%0d | %0s",
                 DATA_WIDTH, MEM_DEPTH, READ_LATENCY, FIFO_DEPTH,
                 total_tests, pass_count, fail_count,
                 (fail_count == 0) ? "PASS" : "FAIL");
        $display("================================================================================");

        if (fail_count != 0) begin
            $fatal(1, "TOP-LEVEL INTEGRATION FAILED (%0d failures)", fail_count);
        end
        $finish;
    end

endmodule
