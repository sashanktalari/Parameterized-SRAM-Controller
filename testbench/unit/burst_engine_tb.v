// ============================================================================
// Testbench:   burst_engine_tb
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 5 — Burst Transaction Engine Unit & Integration Verification
// Description: Connects burst_engine directly to the REAL Stage 2 sram_model,
//              Stage 3 sync_fifo (Write & Read FIFOs), and Stage 4
//              sram_controller_fsm. Uses an independent byte-level golden
//              reference memory to verify burst lengths 1/2/4/8/16, partial
//              byte strobes, base addr 0, end-at-DEPTH-1 boundary, out-of-range
//              and boundary-crossing rejection, invalid burst length, write
//              and read backpressure, mid-burst reset, FSM beat-error abort,
//              consecutive bursts, reproducible random bursts, and real
//              measured latency / throughput metrics.
// ============================================================================

`timescale 1ns/1ps

module burst_engine_tb;

    // ------------------------------------------------------------------------
    // Configurable Parameters (override via iverilog -P flags)
    // ------------------------------------------------------------------------
    parameter integer DATA_WIDTH    = 32;
    parameter integer ADDR_WIDTH    = 8;
    parameter integer MEM_DEPTH     = 256;
    parameter integer READ_LATENCY  = 1;
    parameter integer FIFO_DEPTH    = 8;
    parameter integer MAX_BURST_LEN = 16;
    parameter integer BURST_LEN_W   = 5;  // Wider than 4 to test ERR_BURST_LEN!

    localparam integer BYTE_EN_W = DATA_WIDTH / 8;
    localparam integer WF_WIDTH  = DATA_WIDTH + BYTE_EN_W;

    function integer clog2;
        input integer value;
        integer v;
        begin
            v = value - 1;
            for (clog2 = 0; v > 0; clog2 = clog2 + 1) v = v >> 1;
        end
    endfunction

    localparam integer FIFO_PTR_W = (FIFO_DEPTH <= 2) ? 1 : clog2(FIFO_DEPTH);

    // Error Codes
    localparam [2:0] ERR_NONE           = 3'b000;
    localparam [2:0] ERR_ADDR_OOR       = 3'b001;
    localparam [2:0] ERR_BURST_BOUNDARY = 3'b010;
    localparam [2:0] ERR_BURST_LEN      = 3'b011;
    localparam [2:0] ERR_PROTOCOL       = 3'b110;

    localparam [2:0] BST_IDLE = 3'b000;

    // ------------------------------------------------------------------------
    // Signals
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

    wire                   wr_fifo_wr_en;
    wire [WF_WIDTH-1:0]    wr_fifo_wr_data;
    wire                   wr_fifo_rd_en;
    wire [WF_WIDTH-1:0]    wr_fifo_rd_data;
    wire                   wr_fifo_full, wr_fifo_empty, wr_fifo_af, wr_fifo_ae, wr_fifo_ovf, wr_fifo_unf;
    wire [FIFO_PTR_W:0]    wr_fifo_occ;

    wire                   rd_fifo_wr_en;
    wire [DATA_WIDTH-1:0]  rd_fifo_wr_data;
    reg                    rf_rd_en;
    wire [DATA_WIDTH-1:0]  rf_rd_data;
    wire                   rd_fifo_full, rd_fifo_empty, rd_fifo_af, rd_fifo_ae, rd_fifo_ovf, rd_fifo_unf;
    wire [FIFO_PTR_W:0]    rd_fifo_occ;

    wire                   fsm_wr_req_valid, fsm_wr_req_ready;
    wire [ADDR_WIDTH-1:0]  fsm_wr_req_addr;
    wire                   fsm_rd_req_valid, fsm_rd_req_ready;
    wire [ADDR_WIDTH-1:0]  fsm_rd_req_addr;
    wire                   fsm_cmd_done, fsm_error_valid;
    wire [2:0]             fsm_error_code, fsm_state;
    wire                   fsm_busy, fsm_active_is_write;

    wire                   sram_cs, sram_we, sram_re;
    wire [ADDR_WIDTH-1:0]  sram_addr;
    wire [DATA_WIDTH-1:0]  sram_wdata;
    wire [BYTE_EN_W-1:0]   sram_be;
    wire [DATA_WIDTH-1:0]  sram_rdata;
    wire                   sram_rvalid;
    wire                   sram_addr_err;

    wire                   burst_busy, burst_done, burst_error, last_beat;
    wire [2:0]             error_code, burst_state;
    wire [ADDR_WIDTH-1:0]  curr_addr;
    wire [BURST_LEN_W:0]   beats_remaining, beats_completed;

    // ------------------------------------------------------------------------
    // Independent Byte-Array Reference Memory & Metrics
    // ------------------------------------------------------------------------
    reg [7:0] ref_bytes [0:(MEM_DEPTH * BYTE_EN_W) - 1];
    integer   total_tests, pass_count, fail_count;
    integer   seed, k, b;
    integer   wr16_cycles, rd16_cycles, rd16_bp_cycles;
    integer   wr1_cycles, rd1_cycles;
    integer   cyc_start, cyc_counter;
    reg [31:0] rng;
    reg [1023:0] vcd_path;

    // ------------------------------------------------------------------------
    // Instantiate Real Modules: burst_engine + fsm + 2x sync_fifo + sram_model
    // ------------------------------------------------------------------------
    burst_engine #(
        .DATA_WIDTH    (DATA_WIDTH),
        .ADDR_WIDTH    (ADDR_WIDTH),
        .MEM_DEPTH     (MEM_DEPTH),
        .MAX_BURST_LEN (MAX_BURST_LEN),
        .BURST_LEN_W   (BURST_LEN_W)
    ) dut (
        .clk              (clk),
        .rst              (rst),
        .cmd_valid        (cmd_valid),
        .cmd_ready        (cmd_ready),
        .cmd_is_write     (cmd_is_write),
        .cmd_addr         (cmd_addr),
        .cmd_len          (cmd_len),
        .wr_data_valid    (wr_data_valid),
        .wr_data_ready    (wr_data_ready),
        .wr_data          (wr_data),
        .wr_strb          (wr_strb),
        .wr_fifo_wr_en    (wr_fifo_wr_en),
        .wr_fifo_wr_data  (wr_fifo_wr_data),
        .wr_fifo_full     (wr_fifo_full),
        .fsm_wr_req_valid (fsm_wr_req_valid),
        .fsm_wr_req_ready (fsm_wr_req_ready),
        .fsm_wr_req_addr  (fsm_wr_req_addr),
        .fsm_rd_req_valid (fsm_rd_req_valid),
        .fsm_rd_req_ready (fsm_rd_req_ready),
        .fsm_rd_req_addr  (fsm_rd_req_addr),
        .fsm_cmd_done     (fsm_cmd_done),
        .fsm_error_valid  (fsm_error_valid),
        .fsm_error_code   (fsm_error_code),
        .busy             (burst_busy),
        .burst_done       (burst_done),
        .burst_error      (burst_error),
        .error_code       (error_code),
        .curr_addr        (curr_addr),
        .beats_remaining  (beats_remaining),
        .beats_completed  (beats_completed),
        .last_beat        (last_beat),
        .burst_state      (burst_state)
    );

    sync_fifo #(
        .DATA_WIDTH             (WF_WIDTH),
        .FIFO_DEPTH             (FIFO_DEPTH),
        .ALMOST_FULL_THRESHOLD  (FIFO_DEPTH - 1),
        .ALMOST_EMPTY_THRESHOLD (1)
    ) u_wr_fifo (
        .clk          (clk),
        .rst          (rst),
        .wr_en        (wr_fifo_wr_en),
        .wr_data      (wr_fifo_wr_data),
        .rd_en        (wr_fifo_rd_en),
        .rd_data      (wr_fifo_rd_data),
        .full         (wr_fifo_full),
        .empty        (wr_fifo_empty),
        .almost_full  (wr_fifo_af),
        .almost_empty (wr_fifo_ae),
        .overflow     (wr_fifo_ovf),
        .underflow    (wr_fifo_unf),
        .occupancy    (wr_fifo_occ)
    );

    sync_fifo #(
        .DATA_WIDTH             (DATA_WIDTH),
        .FIFO_DEPTH             (FIFO_DEPTH),
        .ALMOST_FULL_THRESHOLD  (FIFO_DEPTH - 1),
        .ALMOST_EMPTY_THRESHOLD (1)
    ) u_rd_fifo (
        .clk          (clk),
        .rst          (rst),
        .wr_en        (rd_fifo_wr_en),
        .wr_data      (rd_fifo_wr_data),
        .rd_en        (rf_rd_en),
        .rd_data      (rf_rd_data),
        .full         (rd_fifo_full),
        .empty        (rd_fifo_empty),
        .almost_full  (rd_fifo_af),
        .almost_empty (rd_fifo_ae),
        .overflow     (rd_fifo_ovf),
        .underflow    (rd_fifo_unf),
        .occupancy    (rd_fifo_occ)
    );

    sram_controller_fsm #(
        .DATA_WIDTH   (DATA_WIDTH),
        .ADDR_WIDTH   (ADDR_WIDTH),
        .MEM_DEPTH    (MEM_DEPTH),
        .READ_LATENCY (READ_LATENCY),
        .ARB_MODE     (0)
    ) u_fsm (
        .clk             (clk),
        .rst             (rst),
        .wr_req_valid    (fsm_wr_req_valid),
        .wr_req_ready    (fsm_wr_req_ready),
        .wr_req_addr     (fsm_wr_req_addr),
        .rd_req_valid    (fsm_rd_req_valid),
        .rd_req_ready    (fsm_rd_req_ready),
        .rd_req_addr     (fsm_rd_req_addr),
        .wr_fifo_rd_en   (wr_fifo_rd_en),
        .wr_fifo_rd_data (wr_fifo_rd_data),
        .wr_fifo_empty   (wr_fifo_empty),
        .rd_fifo_wr_en   (rd_fifo_wr_en),
        .rd_fifo_wr_data (rd_fifo_wr_data),
        .rd_fifo_full    (rd_fifo_full),
        .sram_cs         (sram_cs),
        .sram_we         (sram_we),
        .sram_re         (sram_re),
        .sram_addr       (sram_addr),
        .sram_wdata      (sram_wdata),
        .sram_be         (sram_be),
        .sram_rdata      (sram_rdata),
        .sram_rvalid     (sram_rvalid),
        .sram_addr_err   (sram_addr_err),
        .busy            (fsm_busy),
        .cmd_done        (fsm_cmd_done),
        .active_is_write (fsm_active_is_write),
        .error_valid     (fsm_error_valid),
        .error_code      (fsm_error_code),
        .fsm_state       (fsm_state)
    );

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
    // Clock Generator, Cycle Counter, and VCD Dump
    // ------------------------------------------------------------------------
    initial clk = 1'b0;
    always #5 clk = ~clk;

    initial cyc_counter = 0;
    always @(posedge clk) cyc_counter <= cyc_counter + 1;

    initial begin
        if (!$value$plusargs("VCD=%s", vcd_path)) begin
            vcd_path = "simulation/waveforms/burst_engine_default.vcd";
        end
        $dumpfile(vcd_path);
        $dumpvars(0, burst_engine_tb);
    end

    // Protocol invariant monitor
    always @(posedge clk) begin
        if (!rst) begin
            if (burst_done && burst_error) begin
                fail_count = fail_count + 1;
                $display("[ASSERT_FAIL] burst_done and burst_error asserted together!");
            end
            if (wr_fifo_ovf || wr_fifo_unf || rd_fifo_ovf || rd_fifo_unf) begin
                fail_count = fail_count + 1;
                $display("[ASSERT_FAIL] Unexpected FIFO error: wr_ovf=%b wr_unf=%b rd_ovf=%b rd_unf=%b",
                         wr_fifo_ovf, wr_fifo_unf, rd_fifo_ovf, rd_fifo_unf);
            end
            if (sram_we && sram_re) begin
                fail_count = fail_count + 1;
                $display("[ASSERT_FAIL] sram_we && sram_re conflict!");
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
                make_data[mb*8 +: 8] = (tag[7:0] + (mb[7:0] * 8'h1D)) ^ 8'h5A;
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
            rf_rd_en      = 1'b0;
            @(posedge clk); #1;
            @(posedge clk); #1;
            @(negedge clk);
            rst = 1'b0;
            #1;
        end
    endtask

    // Write burst driver: streams beats concurrently with active burst,
    // respecting wr_data_ready backpressure, and updates ref_bytes!
    task run_write_burst;
        input [ADDR_WIDTH-1:0]  base_addr;
        input [BURST_LEN_W-1:0] len_enc;
        input integer           data_seed;
        input [BYTE_EN_W-1:0]   strb_mask;
        input integer           prod_delay; // 0 = fast, >0 = slow producer bubbles
        output integer          elapsed_cyc;
        integer total_beats;
        integer sent;
        integer wait_cnt;
        integer sb;
        integer d;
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
            cyc_start    = cyc_counter;
            @(posedge clk); #1;
            @(negedge clk);
            cmd_valid    = 1'b0;

            while (!burst_done && !burst_error && wait_cnt < 400) begin
                if (sent < total_beats) begin
                    if (prod_delay > 0) begin
                        wr_data_valid = 1'b0;
                        for (d = 0; d < prod_delay; d = d + 1) begin
                            @(posedge clk); #1;
                            @(negedge clk);
                        end
                    end
                    wword         = make_data(data_seed + sent);
                    wr_data_valid = 1'b1;
                    wr_data       = wword;
                    wr_strb       = strb_mask;
                    @(posedge clk); #1;
                    if (wr_data_ready) begin
                        for (sb = 0; sb < BYTE_EN_W; sb = sb + 1) begin
                            if (strb_mask[sb]) begin
                                ref_bytes[(base_addr + sent)*BYTE_EN_W + sb] = wword[sb*8 +: 8];
                            end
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

            elapsed_cyc = cyc_counter - cyc_start;
            check_bit(burst_done,  1'b1, "WR burst completed");
            check_bit(burst_error, 1'b0, "WR burst no error");
            check_val(beats_completed, total_beats, "WR beats_completed exact");
            @(posedge clk); #1; // settle in IDLE
        end
    endtask

    // Read burst driver: drains Read FIFO concurrently (with optional slow consumer
    // backpressure!), comparing every returned word against ref_bytes.
    task run_read_burst;
        input [ADDR_WIDTH-1:0]  base_addr;
        input [BURST_LEN_W-1:0] len_enc;
        input integer           cons_delay; // 0 = eager drain, >0 = backpressure
        output integer          elapsed_cyc;
        integer total_beats;
        integer recvd;
        integer wait_cnt;
        integer d;
        begin
            total_beats = len_enc + 1;
            recvd       = 0;
            wait_cnt    = 0;

            @(negedge clk);
            cmd_valid    = 1'b1;
            cmd_is_write = 1'b0;
            cmd_addr     = base_addr;
            cmd_len      = len_enc;
            cyc_start    = cyc_counter;
            @(posedge clk); #1;
            @(negedge clk);
            cmd_valid    = 1'b0;

            while (((recvd < total_beats) || burst_busy) && !burst_error && wait_cnt < 500) begin
                if (!rd_fifo_empty) begin
                    if (cons_delay > 0) begin
                        rf_rd_en = 1'b0;
                        for (d = 0; d < cons_delay; d = d + 1) begin
                            @(posedge clk); #1;
                            @(negedge clk);
                        end
                    end
                    rf_rd_en = 1'b1;
                    @(posedge clk); #1;
                    check_val(rf_rd_data, get_ref_word(base_addr + recvd), "RD burst beat match");
                    recvd = recvd + 1;
                    @(negedge clk);
                    rf_rd_en = 1'b0;
                end else begin
                    @(posedge clk); #1;
                    @(negedge clk);
                end
                wait_cnt = wait_cnt + 1;
            end

            elapsed_cyc = cyc_counter - cyc_start;
            check_bit(burst_error, 1'b0, "RD burst no error");
            check_val(recvd, total_beats, "RD all beats received");
            check_bit(rd_fifo_empty, 1'b1, "RD FIFO clean empty");
        end
    endtask

    // Invalid command expectation check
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

            wait_cnt = 0;
            while (!burst_error && !burst_done && wait_cnt < 20) begin
                @(posedge clk); #1;
                wait_cnt = wait_cnt + 1;
            end
            check_bit (burst_error, 1'b1,    label);
            check_code(error_code,  exp_err, "Expected error_code");
            check_bit (burst_done,  1'b0,    "No burst_done on error");
            @(posedge clk); #1;
            check_bit (burst_error, 1'b0,    "burst_error pulse clears");
            check_code(burst_state, BST_IDLE,"Recovers to BST_IDLE");
        end
    endtask

    // ------------------------------------------------------------------------
    // Main Verification Sequence
    // ------------------------------------------------------------------------
    integer dummy_cyc;
    integer r_base, r_len;

    initial begin
        rst           = 1'b1;
        cmd_valid     = 1'b0;
        cmd_is_write  = 1'b0;
        cmd_addr      = 0;
        cmd_len       = 0;
        wr_data_valid = 1'b0;
        wr_data       = 0;
        wr_strb       = 0;
        rf_rd_en      = 1'b0;
        total_tests   = 0;
        pass_count    = 0;
        fail_count    = 0;
        wr1_cycles    = 0; rd1_cycles = 0;
        wr16_cycles   = 0; rd16_cycles = 0; rd16_bp_cycles = 0;
        seed          = 32'h2026_1226 + DATA_WIDTH + READ_LATENCY;

        for (b = 0; b < (MEM_DEPTH * BYTE_EN_W); b = b + 1) begin
            ref_bytes[b] = 8'h00;
        end

        $display("================================================================================");
        $display("  Burst Engine + FSM + FIFO + SRAM | DATA=%0d DEPTH=%0d LAT=%0d FIFO=%0d",
                 DATA_WIDTH, MEM_DEPTH, READ_LATENCY, FIFO_DEPTH);
        $display("================================================================================");

        do_reset;
        check_code(burst_state, BST_IDLE, "Post-reset BST_IDLE");
        check_bit (cmd_ready,   1'b1,     "Post-reset cmd_ready=1");

        // 1. Single-beat write & read burst (len = 0 -> 1 beat)
        run_write_burst(0, 0, 10, {BYTE_EN_W{1'b1}}, 0, wr1_cycles);
        run_read_burst (0, 0, 0, rd1_cycles);

        // 2. Burst lengths 2, 4, 8, 16 (base addr 0 & consecutive offsets)
        run_write_burst(0,  1,  20, {BYTE_EN_W{1'b1}}, 0, dummy_cyc);
        run_read_burst (0,  1,  0,  dummy_cyc);

        run_write_burst(4,  3,  40, {BYTE_EN_W{1'b1}}, 0, dummy_cyc);
        run_read_burst (4,  3,  0,  dummy_cyc);

        run_write_burst(8,  7,  60, {BYTE_EN_W{1'b1}}, 0, dummy_cyc);
        run_read_burst (8,  7,  0,  dummy_cyc);

        run_write_burst(16, 15, 80, {BYTE_EN_W{1'b1}}, 0, wr16_cycles);
        run_read_burst (16, 15, 0,  rd16_cycles);

        // 3. Partial byte-enable burst write (alternating/single lane mask + verify)
        run_write_burst(16, 3, 120, {{(BYTE_EN_W-1){1'b0}}, 1'b1}, 0, dummy_cyc);
        run_read_burst (16, 3, 0, dummy_cyc);
        // Zero strobe no-op burst must preserve existing words
        run_write_burst(16, 3, 200, {BYTE_EN_W{1'b0}}, 0, dummy_cyc);
        run_read_burst (16, 3, 0, dummy_cyc);

        // 4. Burst ending exactly at final valid address (MEM_DEPTH - 1)
        run_write_burst(MEM_DEPTH - 4, 3, 150, {BYTE_EN_W{1'b1}}, 0, dummy_cyc);
        run_read_burst (MEM_DEPTH - 4, 3, 0, dummy_cyc);

        // 5. Boundary, OOR, and invalid burst length errors
        run_expect_error(1'b1, MEM_DEPTH - 2, 3, ERR_BURST_BOUNDARY, "WR crosses boundary");
        run_expect_error(1'b0, MEM_DEPTH - 2, 3, ERR_BURST_BOUNDARY, "RD crosses boundary");
        if (MEM_DEPTH < (1 << ADDR_WIDTH)) begin
            run_expect_error(1'b1, MEM_DEPTH, 0, ERR_ADDR_OOR, "WR OOR base addr");
            run_expect_error(1'b0, MEM_DEPTH, 0, ERR_ADDR_OOR, "RD OOR base addr");
        end
        run_expect_error(1'b1, 0, MAX_BURST_LEN, ERR_BURST_LEN, "WR len > MAX_BURST_LEN");
        run_expect_error(1'b0, 0, MAX_BURST_LEN + 2, ERR_BURST_LEN, "RD len > MAX_BURST_LEN");

        // Verify boundary rejection did NOT corrupt MEM_DEPTH-2 .. MEM_DEPTH-1
        run_read_burst(MEM_DEPTH - 4, 3, 0, dummy_cyc);

        // 6. Read backpressure test (16-beat burst, slow consumer delay=4 cycles)
        run_read_burst(16, 15, 4, rd16_bp_cycles);

        // 7. Write slow-producer test (bubbles between write beats)
        run_write_burst(32, 3, 180, {BYTE_EN_W{1'b1}}, 2, dummy_cyc);
        run_read_burst (32, 3, 0, dummy_cyc);

        // 8. Reset during active burst (clean recovery)
        @(negedge clk);
        cmd_valid    = 1'b1;
        cmd_is_write = 1'b1;
        cmd_addr     = 40;
        cmd_len      = 7; // 8-beat write burst with no data yet
        @(posedge clk); #1;
        @(negedge clk);
        cmd_valid    = 1'b0;
        @(posedge clk); #1;
        @(posedge clk); #1;
        check_bit(burst_busy, 1'b1, "Active burst busy before reset");
        do_reset;
        check_code(burst_state, BST_IDLE, "Mid-burst reset -> BST_IDLE");
        check_bit (cmd_ready,   1'b1,     "Mid-burst reset -> cmd_ready=1");

        // 9. Error injected from FSM mid-burst (verifies safe abort & forwarding)
        @(negedge clk);
        cmd_valid    = 1'b1;
        cmd_is_write = 1'b0;
        cmd_addr     = 0;
        cmd_len      = 3;
        @(posedge clk); #1;
        @(negedge clk);
        cmd_valid    = 1'b0;
        // Wait until FSM enters ST_RD_WAIT_LAT / WAIT_DONE then pulse synthetic error
        repeat (3) @(posedge clk);
        force u_fsm.error_valid = 1'b1;
        force u_fsm.error_code  = ERR_PROTOCOL;
        @(posedge clk); #1;
        release u_fsm.error_valid;
        release u_fsm.error_code;
        check_bit (burst_error, 1'b1,         "FSM mid-burst err aborts burst");
        check_code(error_code,  ERR_PROTOCOL, "Forwarded ERR_PROTOCOL code");
        @(posedge clk); #1;
        check_code(burst_state, BST_IDLE,     "Recovers cleanly after FSM err");
        // Flush any in-flight beat buffered in u_rd_fifo from the aborted read burst
        do_reset;

        // 10. Deterministic randomized burst sequences (8 WR+RD pairs)
        for (k = 0; k < 8; k = k + 1) begin
            rng    = $random(seed);
            r_len  = rng[3:0]; // 0..15 -> 1..16 beats
            r_base = rng[15:8] % (MEM_DEPTH - (r_len + 1));
            run_write_burst(r_base[ADDR_WIDTH-1:0], r_len[BURST_LEN_W-1:0], 200 + k*16,
                            (k[0] ? {BYTE_EN_W{1'b1}} : rng[23:16]), 0, dummy_cyc);
            run_read_burst (r_base[ADDR_WIDTH-1:0], r_len[BURST_LEN_W-1:0], 0, dummy_cyc);
        end

        // --------------------------------------------------------------------
        // Summary + Actual Performance Metrics
        // --------------------------------------------------------------------
        $display("  PERF | WR1=%0dcyc RD1=%0dcyc | WR16=%0dcyc (%.2f cyc/beat) | RD16=%0dcyc (%.2f cyc/beat) | RD16_BP=%0dcyc (%.2f cyc/beat)",
                 wr1_cycles, rd1_cycles,
                 wr16_cycles,    wr16_cycles / 16.0,
                 rd16_cycles,    rd16_cycles / 16.0,
                 rd16_bp_cycles, rd16_bp_cycles / 16.0);
        $display("  SUMMARY | DATA=%0d DEPTH=%0d LAT=%0d FIFO=%0d | Total=%0d Passed=%0d Failed=%0d | %0s",
                 DATA_WIDTH, MEM_DEPTH, READ_LATENCY, FIFO_DEPTH,
                 total_tests, pass_count, fail_count,
                 (fail_count == 0) ? "PASS" : "FAIL");
        $display("================================================================================");

        if (fail_count != 0) begin
            $fatal(1, "BURST ENGINE VERIFICATION FAILED (%0d failures)", fail_count);
        end
        $finish;
    end

endmodule
