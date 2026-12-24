// ============================================================================
// Testbench:   sram_controller_advanced_tb
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 7 — Advanced Functional Verification
// Description: Comprehensive directed + constrained-random verification suite
//              targeting the ACTUAL synthesizable sram_controller_top and
//              external Stage 2 sram_model (zero behavioral substitutes).
//
// Features:
//   - All 20 required directed test categories (single/multi-beat bursts,
//     back-to-back/alternating R/W, partial bytes, all-0/all-1/walking-1/
//     walking-0, address/length/boundary errors, read/write backpressure,
//     mid-burst write/read reset, injected ERR_PROTOCOL mid-burst abort,
//     error recovery, consecutive commands, simultaneous cmd + data).
//   - Deterministic constrained-random stimulus using reproducible $random
//     seeds (random R/W, lengths, addresses, data, strobes, read backpressure,
//     write-data bubbles, idle gaps, illegal commands, and safe/active resets).
//   - Independent byte-array golden reference model + host-to-SRAM write beat
//     alignment queue verifying every single sram_we beat matches host intent.
//   - Cycle-stamped procedural protocol assertions (Icarus Verilog 12.0 safe),
//     including valid/data stability checks while rd_data_ready == 0.
//   - Explicit software functional coverage counters & bin percentages.
//
// Note:        Verilog-2001 / -g2012 compatible for Icarus Verilog 12.0.
//              Does NOT claim formal coverage closure or SVA support.
// ============================================================================

`timescale 1ns/1ps

module sram_controller_advanced_tb;

    // ------------------------------------------------------------------------
    // Configurable Parameters (override via iverilog -P flags)
    // ------------------------------------------------------------------------
    parameter integer DATA_WIDTH    = 32;
    parameter integer ADDR_WIDTH    = 8;
    parameter integer MEM_DEPTH     = 256;
    parameter integer READ_LATENCY  = 1;
    parameter integer FIFO_DEPTH    = 8;
    parameter integer MAX_BURST_LEN = 16;
    parameter integer BURST_LEN_W   = 5;
    parameter integer ARB_MODE      = 0;
    parameter integer SEED_INIT     = 32'h5A17_0001;
    parameter integer NUM_RAND_TXNS = 120;

    localparam integer BYTE_EN_W = DATA_WIDTH / 8;
    localparam integer AF_THRESH = FIFO_DEPTH - 2;
    localparam integer AE_THRESH = (FIFO_DEPTH >= 4) ? 2 : 1;

    localparam [2:0] ERR_NONE           = 3'b000;
    localparam [2:0] ERR_ADDR_OOR       = 3'b001;
    localparam [2:0] ERR_BURST_BOUNDARY = 3'b010;
    localparam [2:0] ERR_BURST_LEN      = 3'b011;
    localparam [2:0] ERR_PROTOCOL       = 3'b110;

    localparam [2:0] FSM_ST_RD_WAIT_LAT = 3'b101;
    localparam integer Q_DEPTH          = 1024;

    // ------------------------------------------------------------------------
    // DUT & External SRAM Signals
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
    // External Stage 2 SRAM Model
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
    // Clock & Waveform Dump
    // ------------------------------------------------------------------------
    initial clk = 1'b0;
    always #5 clk = ~clk;

    reg [1023:0] vcd_path;
    initial begin
        if (!$value$plusargs("VCD=%s", vcd_path)) begin
            vcd_path = "simulation/waveforms/sram_controller_adv_default.vcd";
        end
        $dumpfile(vcd_path);
        $dumpvars(0, sram_controller_advanced_tb);
    end

    // ------------------------------------------------------------------------
    // Global Counters, Reference Model, & Write-Stream Monitor Queue
    // ------------------------------------------------------------------------
    reg [7:0]           ref_bytes [0:(MEM_DEPTH * BYTE_EN_W) - 1];
    reg [DATA_WIDTH-1:0] wr_q_data [0:Q_DEPTH-1];
    reg [BYTE_EN_W-1:0]  wr_q_strb [0:Q_DEPTH-1];
    integer             wr_q_head, wr_q_tail, wr_q_count;

    // Active burst tracker for protocol assertions
    reg                 mon_active;
    reg                 mon_is_wr;
    reg [ADDR_WIDTH-1:0] mon_base_addr;
    integer             mon_exp_beats;
    integer             mon_wr_beats_seen;
    integer             mon_rd_beats_seen;
    reg                 mon_expect_reject;
    reg                 mon_got_term;

    // Previous cycle read-data stability tracking
    reg                 prev_rd_stall;
    reg [DATA_WIDTH-1:0] prev_rd_data;
    reg                 prev_cmd_valid_blocked;
    reg [2:0]           prev_burst_state;
    reg                 check_wr_align;

    integer             cyc;
    integer             seed;
    integer             total_tests, pass_count, fail_count, assert_fail_count;
    integer             committed_sram_writes;
    integer             total_sram_reads;
    integer             active_wr_commits;
    integer             i, j;

    // Transaction sequence tracker
    reg                 has_prev_txn;
    reg                 prev_txn_is_wr;
    reg                 last_was_err;
    reg                 last_was_rst;

    // ------------------------------------------------------------------------
    // Functional Coverage Counters
    // ------------------------------------------------------------------------
    integer cov_wr_txn, cov_rd_txn;
    integer cov_len_1, cov_len_2, cov_len_4, cov_len_8, cov_len_16, cov_len_other;
    integer cov_addr_zero, cov_addr_one, cov_addr_last, cov_addr_end_mem;
    integer cov_strb_zero, cov_strb_all, cov_strb_single, cov_strb_mixed;
    integer cov_wr_fifo_full, cov_wr_fifo_empty, cov_rd_fifo_full, cov_rd_fifo_empty;
    integer cov_rd_bp_cyc, cov_wr_bp_cyc, cov_rd_valid_hold_cyc;
    integer cov_rst_idle, cov_rst_active_wr, cov_rst_active_rd;
    integer cov_err_oor, cov_err_bnd, cov_err_len, cov_err_proto;
    integer cov_rec_after_err, cov_rec_after_rst;
    integer cov_seq_ww, cov_seq_rr, cov_seq_wr, cov_seq_rw;
    reg [7:0] cov_fsm_states;
    reg [7:0] cov_burst_states;

    integer cov_bins_hit, cov_bins_total;

    // ------------------------------------------------------------------------
    // Cycle-Sampled Protocol Assertions, Reference Write Commit, & Coverage
    // ------------------------------------------------------------------------
    integer ab;
    integer wr_exp_addr;
    always @(posedge clk) begin
        cyc = cyc + 1;

        if (rst) begin
            prev_rd_stall          <= 1'b0;
            prev_cmd_valid_blocked <= 1'b0;
            prev_burst_state       <= 3'b000;
            wr_q_head              = 0;
            wr_q_tail              = 0;
            wr_q_count             = 0;
            mon_active             <= 1'b0;
            mon_got_term           <= 1'b0;
            if (busy && mon_is_wr) begin
                cov_rst_active_wr = cov_rst_active_wr + 1;
            end else if (busy && !mon_is_wr) begin
                cov_rst_active_rd = cov_rst_active_rd + 1;
            end else begin
                cov_rst_idle = cov_rst_idle + 1;
            end
        end else begin
            // Record FSM & burst engine states visited
            cov_fsm_states[fsm_state]     = 1'b1;
            cov_burst_states[burst_state] = 1'b1;

            if (wr_fifo_full)  cov_wr_fifo_full  = cov_wr_fifo_full + 1;
            if (wr_fifo_empty) cov_wr_fifo_empty = cov_wr_fifo_empty + 1;
            if (rd_fifo_full)  cov_rd_fifo_full  = cov_rd_fifo_full + 1;
            if (rd_fifo_empty) cov_rd_fifo_empty = cov_rd_fifo_empty + 1;
            if (rd_data_valid && !rd_data_ready) cov_rd_bp_cyc = cov_rd_bp_cyc + 1;
            if (wr_data_valid && !wr_data_ready) cov_wr_bp_cyc = cov_wr_bp_cyc + 1;

            // Assertion 1: Contradictory status signals
            if (burst_done && burst_error) begin
                assert_fail_count = assert_fail_count + 1;
                fail_count        = fail_count + 1;
                $display("[ASSERT_FAIL] cyc=%0d | Simultaneous burst_done & burst_error", cyc);
            end
            if (sram_we && sram_re) begin
                assert_fail_count = assert_fail_count + 1;
                fail_count        = fail_count + 1;
                $display("[ASSERT_FAIL] cyc=%0d | Simultaneous sram_we & sram_re", cyc);
            end
            if (wr_fifo_full && wr_fifo_empty) begin
                assert_fail_count = assert_fail_count + 1;
                fail_count        = fail_count + 1;
                $display("[ASSERT_FAIL] cyc=%0d | wr_fifo_full & wr_fifo_empty both 1", cyc);
            end
            if (rd_fifo_full && rd_fifo_empty) begin
                assert_fail_count = assert_fail_count + 1;
                fail_count        = fail_count + 1;
                $display("[ASSERT_FAIL] cyc=%0d | rd_fifo_full & rd_fifo_empty both 1", cyc);
            end

            // Assertion 2: No FIFO overflow or underflow
            if (wr_fifo_ovf || wr_fifo_unf || rd_fifo_ovf || rd_fifo_unf) begin
                assert_fail_count = assert_fail_count + 1;
                fail_count        = fail_count + 1;
                $display("[ASSERT_FAIL] cyc=%0d | FIFO fault wr_ovf=%b wr_unf=%b rd_ovf=%b rd_unf=%b",
                         cyc, wr_fifo_ovf, wr_fifo_unf, rd_fifo_ovf, rd_fifo_unf);
            end

            // Assertion 3: Valid SRAM access range & no burst wraparound
            if (sram_cs && (sram_we || sram_re)) begin
                if ({1'b0, sram_addr} >= MEM_DEPTH) begin
                    assert_fail_count = assert_fail_count + 1;
                    fail_count        = fail_count + 1;
                    $display("[ASSERT_FAIL] cyc=%0d | Invalid SRAM addr=%0d >= MEM_DEPTH=%0d",
                             cyc, sram_addr, MEM_DEPTH);
                end
                if (mon_active && !mon_expect_reject) begin
                    wr_exp_addr = mon_base_addr + (sram_we ? mon_wr_beats_seen : mon_rd_beats_seen);
                    if (sram_addr !== wr_exp_addr[ADDR_WIDTH-1:0]) begin
                        assert_fail_count = assert_fail_count + 1;
                        fail_count        = fail_count + 1;
                        $display("[ASSERT_FAIL] cyc=%0d | Burst addr mismatch/wrap act=%0d exp=%0d base=%0d beat=%0d",
                                 cyc, sram_addr, wr_exp_addr, mon_base_addr,
                                 sram_we ? mon_wr_beats_seen : mon_rd_beats_seen);
                    end
                end
            end

            // Assertion 4: Read valid & data stability while rd_data_ready == 0
            if (prev_rd_stall) begin
                cov_rd_valid_hold_cyc = cov_rd_valid_hold_cyc + 1;
                if (rd_data_valid !== 1'b1) begin
                    assert_fail_count = assert_fail_count + 1;
                    fail_count        = fail_count + 1;
                    $display("[ASSERT_FAIL] cyc=%0d | rd_data_valid dropped while stalled!", cyc);
                end else if (rd_data !== prev_rd_data) begin
                    assert_fail_count = assert_fail_count + 1;
                    fail_count        = fail_count + 1;
                    $display("[ASSERT_FAIL] cyc=%0d | rd_data changed while stalled! prev=0x%0h cur=0x%0h",
                             cyc, prev_rd_data, rd_data);
                end
            end
            prev_rd_stall <= (rd_data_valid && !rd_data_ready);
            prev_rd_data  <= rd_data;

            // Assertion 5: No command accepted while cmd_ready == 0 (burst_state must not jump from busy to BST_VALIDATE)
            if (!cmd_ready && cmd_valid) begin
                prev_cmd_valid_blocked <= 1'b1;
                if (burst_state == 3'b001 && prev_burst_state != 3'b000) begin
                    assert_fail_count = assert_fail_count + 1;
                    fail_count        = fail_count + 1;
                    $display("[ASSERT_FAIL] cyc=%0d | Command accepted while not ready!", cyc);
                end
            end else begin
                prev_cmd_valid_blocked <= 1'b0;
            end
            prev_burst_state <= burst_state;

            // Track accepted host write beats into monitor alignment queue
            if (wr_data_valid && wr_data_ready) begin
                if (wr_q_count < Q_DEPTH) begin
                    wr_q_data[wr_q_tail] = wr_data;
                    wr_q_strb[wr_q_tail] = wr_strb;
                    wr_q_tail            = (wr_q_tail + 1) % Q_DEPTH;
                    wr_q_count           = wr_q_count + 1;
                end else begin
                    assert_fail_count = assert_fail_count + 1;
                    fail_count        = fail_count + 1;
                    $display("[ASSERT_FAIL] cyc=%0d | TB write monitor queue overflow", cyc);
                end
                record_strb_cov(wr_strb);
            end

            // Track actual committed SRAM writes + verify exact write-data/strobe alignment
            if (sram_cs && sram_we && !sram_re && ({1'b0, sram_addr} < MEM_DEPTH)) begin
                if (check_wr_align) begin
                    if (wr_q_count == 0) begin
                        assert_fail_count = assert_fail_count + 1;
                        fail_count        = fail_count + 1;
                        $display("[ASSERT_FAIL] cyc=%0d | Unexpected sram_we with empty host queue addr=%0d",
                                 cyc, sram_addr);
                    end else begin
                        if (sram_wdata !== wr_q_data[wr_q_head] || sram_be !== wr_q_strb[wr_q_head]) begin
                            assert_fail_count = assert_fail_count + 1;
                            fail_count        = fail_count + 1;
                            $display("[ASSERT_FAIL] cyc=%0d | WR align mismatch addr=%0d act={%b,0x%0h} exp={%b,0x%0h}",
                                     cyc, sram_addr, sram_be, sram_wdata,
                                     wr_q_strb[wr_q_head], wr_q_data[wr_q_head]);
                        end
                        wr_q_head  = (wr_q_head + 1) % Q_DEPTH;
                        wr_q_count = wr_q_count - 1;
                    end
                end
                for (ab = 0; ab < BYTE_EN_W; ab = ab + 1) begin
                    if (sram_be[ab]) begin
                        ref_bytes[sram_addr * BYTE_EN_W + ab] = sram_wdata[ab*8 +: 8];
                    end
                end
                committed_sram_writes = committed_sram_writes + 1;
                active_wr_commits     = active_wr_commits + 1;
                if (mon_active) mon_wr_beats_seen = mon_wr_beats_seen + 1;
            end

            if (sram_cs && sram_re && !sram_we && ({1'b0, sram_addr} < MEM_DEPTH)) begin
                total_sram_reads = total_sram_reads + 1;
                if (mon_active) mon_rd_beats_seen = mon_rd_beats_seen + 1;
            end

            // Assertion 6: No completion before final beat & no duplicate termination
            if (burst_done) begin
                if (mon_active && mon_got_term) begin
                    assert_fail_count = assert_fail_count + 1;
                    fail_count        = fail_count + 1;
                    $display("[ASSERT_FAIL] cyc=%0d | Duplicate burst_done/error for one command!", cyc);
                end
                if (mon_active && !mon_expect_reject && (beats_completed !== mon_exp_beats[BURST_LEN_W:0])) begin
                    assert_fail_count = assert_fail_count + 1;
                    fail_count        = fail_count + 1;
                    $display("[ASSERT_FAIL] cyc=%0d | Early/wrong completion beats_completed=%0d exp=%0d",
                             cyc, beats_completed, mon_exp_beats);
                end
                mon_got_term <= 1'b1;
                mon_active   <= 1'b0;
            end

            if (burst_error) begin
                if (mon_active && mon_got_term) begin
                    assert_fail_count = assert_fail_count + 1;
                    fail_count        = fail_count + 1;
                    $display("[ASSERT_FAIL] cyc=%0d | Duplicate termination on burst_error!", cyc);
                end
                mon_got_term <= 1'b1;
                mon_active   <= 1'b0;
            end

            // Start monitoring on command handshake
            if (cmd_valid && cmd_ready) begin
                mon_active        <= 1'b1;
                mon_is_wr         <= cmd_is_write;
                mon_base_addr     <= cmd_addr;
                mon_exp_beats     <= cmd_len + 1;
                mon_wr_beats_seen <= 0;
                mon_rd_beats_seen <= 0;
                mon_got_term      <= 1'b0;
                mon_expect_reject <= (((cmd_len + 1) > MAX_BURST_LEN) ||
                                      ({1'b0, cmd_addr} >= MEM_DEPTH) ||
                                      (({1'b0, cmd_addr} + cmd_len + 1) > MEM_DEPTH));
            end
        end
    end

    // ------------------------------------------------------------------------
    // Helpers & Check Tasks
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

    function [DATA_WIDTH-1:0] rand_word;
        input integer dummy;
        integer rw_i;
        reg [31:0] rv;
        begin
            rand_word = {DATA_WIDTH{1'b0}};
            for (rw_i = 0; rw_i < BYTE_EN_W; rw_i = rw_i + 1) begin
                rv = $random(seed);
                rand_word[rw_i*8 +: 8] = rv[7:0];
            end
        end
    endfunction

    function [BYTE_EN_W-1:0] rand_strobe;
        input integer mode;
        reg [31:0] rs;
        begin
            rs = $random(seed);
            case (mode)
                0: rand_strobe = {BYTE_EN_W{1'b1}};
                1: rand_strobe = {BYTE_EN_W{1'b0}};
                2: rand_strobe = {{(BYTE_EN_W-1){1'b0}}, 1'b1} << (rs[7:0] % BYTE_EN_W);
                default: begin
                    rand_strobe = rs[BYTE_EN_W-1:0];
                    if (rand_strobe == 0) rand_strobe = {{(BYTE_EN_W-1){1'b0}}, 1'b1};
                end
            endcase
        end
    endfunction

    task record_len_cov;
        input integer beats;
        begin
            case (beats)
                1:  cov_len_1     = cov_len_1 + 1;
                2:  cov_len_2     = cov_len_2 + 1;
                4:  cov_len_4     = cov_len_4 + 1;
                8:  cov_len_8     = cov_len_8 + 1;
                16: cov_len_16    = cov_len_16 + 1;
                default: cov_len_other = cov_len_other + 1;
            endcase
        end
    endtask

    task record_addr_cov;
        input integer base_a;
        input integer beats;
        begin
            if (base_a == 0)             cov_addr_zero    = cov_addr_zero + 1;
            if (base_a == 1)             cov_addr_one     = cov_addr_one + 1;
            if (base_a == MEM_DEPTH - 1) cov_addr_last    = cov_addr_last + 1;
            if (base_a + beats == MEM_DEPTH) cov_addr_end_mem = cov_addr_end_mem + 1;
        end
    endtask

    task record_strb_cov;
        input [BYTE_EN_W-1:0] s;
        integer sb_i, pop;
        begin
            pop = 0;
            for (sb_i = 0; sb_i < BYTE_EN_W; sb_i = sb_i + 1) begin
                if (s[sb_i]) pop = pop + 1;
            end
            if (pop == 0)              cov_strb_zero   = cov_strb_zero + 1;
            else if (pop == BYTE_EN_W) cov_strb_all    = cov_strb_all + 1;
            else if (pop == 1)         cov_strb_single = cov_strb_single + 1;
            else                       cov_strb_mixed  = cov_strb_mixed + 1;
        end
    endtask

    task record_txn_seq_cov;
        input is_wr;
        begin
            if (is_wr) cov_wr_txn = cov_wr_txn + 1;
            else       cov_rd_txn = cov_rd_txn + 1;

            if (has_prev_txn) begin
                if ( prev_txn_is_wr &&  is_wr) cov_seq_ww = cov_seq_ww + 1;
                if (!prev_txn_is_wr && !is_wr) cov_seq_rr = cov_seq_rr + 1;
                if ( prev_txn_is_wr && !is_wr) cov_seq_wr = cov_seq_wr + 1;
                if (!prev_txn_is_wr &&  is_wr) cov_seq_rw = cov_seq_rw + 1;
            end
            has_prev_txn   = 1'b1;
            prev_txn_is_wr = is_wr;

            if (last_was_err) begin
                cov_rec_after_err = cov_rec_after_err + 1;
                last_was_err      = 1'b0;
            end
            if (last_was_rst) begin
                cov_rec_after_rst = cov_rec_after_rst + 1;
                last_was_rst      = 1'b0;
            end
        end
    endtask

    task check_val;
        input [DATA_WIDTH-1:0] act;
        input [DATA_WIDTH-1:0] exp;
        input [383:0]          label;
        begin
            total_tests = total_tests + 1;
            if (act !== exp) begin
                fail_count = fail_count + 1;
                $display("[FAIL] #%0d cyc=%0d | %0s | act=0x%0h exp=0x%0h",
                         total_tests, cyc, label, act, exp);
            end else begin
                pass_count = pass_count + 1;
            end
        end
    endtask

    task check_bit;
        input         act;
        input         exp;
        input [383:0] label;
        begin
            total_tests = total_tests + 1;
            if (act !== exp) begin
                fail_count = fail_count + 1;
                $display("[FAIL] #%0d cyc=%0d | %0s | act=%b exp=%b",
                         total_tests, cyc, label, act, exp);
            end else begin
                pass_count = pass_count + 1;
            end
        end
    endtask

    task check_code;
        input [2:0]   act;
        input [2:0]   exp;
        input [383:0] label;
        begin
            total_tests = total_tests + 1;
            if (act !== exp) begin
                fail_count = fail_count + 1;
                $display("[FAIL] #%0d cyc=%0d | %0s | act=%b exp=%b",
                         total_tests, cyc, label, act, exp);
            end else begin
                pass_count = pass_count + 1;
            end
        end
    endtask

    task do_reset;
        input integer cycles;
        begin
            @(negedge clk);
            rst           = 1'b1;
            cmd_valid     = 1'b0;
            wr_data_valid = 1'b0;
            rd_data_ready = 1'b0;
            repeat (cycles) begin
                @(posedge clk); #1;
            end
            @(negedge clk);
            rst = 1'b0;
            #1;
            last_was_rst = 1'b1;
        end
    endtask

    // Write burst supporting simultaneous cmd+data, custom beat arrays, and optional wr bubbles
    reg [DATA_WIDTH-1:0] pat_data [0:MAX_BURST_LEN-1];
    reg [BYTE_EN_W-1:0]  pat_strb [0:MAX_BURST_LEN-1];

    task exec_wr_burst_pat;
        input integer base_addr;
        input integer beats;
        input         simul_cmd_data;
        input integer wr_delay_max;   // 0 = back-to-back, >0 = random bubbles
        input         wait_gap_after; // 0 = consecutive next cycle
        integer sent, wait_cnt, gap_r, d_left;
        begin
            sent     = 0;
            wait_cnt = 0;
            d_left   = 0;

            @(negedge clk);
            cmd_valid    = 1'b1;
            cmd_is_write = 1'b1;
            cmd_addr     = base_addr[ADDR_WIDTH-1:0];
            cmd_len      = (beats - 1);

            if (simul_cmd_data && (beats > 0)) begin
                wr_data_valid = 1'b1;
                wr_data       = pat_data[0];
                wr_strb       = pat_strb[0];
            end

            @(posedge clk); #1;
            if (simul_cmd_data && wr_data_ready) begin
                sent = 1;
            end
            @(negedge clk);
            cmd_valid     = 1'b0;
            wr_data_valid = 1'b0;

            while (!burst_done && !burst_error && wait_cnt < 1000) begin
                if (sent < beats) begin
                    if (d_left > 0) begin
                        d_left        = d_left - 1;
                        wr_data_valid = 1'b0;
                    end else begin
                        wr_data_valid = 1'b1;
                        wr_data       = pat_data[sent];
                        wr_strb       = pat_strb[sent];
                    end
                    @(posedge clk); #1;
                    if (wr_data_valid && wr_data_ready) begin
                        sent = sent + 1;
                        if (wr_delay_max > 0) begin
                            gap_r  = $random(seed);
                            d_left = (gap_r < 0 ? -gap_r : gap_r) % (wr_delay_max + 1);
                        end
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
            check_bit(burst_error, 1'b0, "WR no burst_error");
            check_val(beats_completed, beats, "WR beats_completed");
            check_val(sent, beats, "WR exact beats sent");

            record_len_cov(beats);
            record_addr_cov(base_addr, beats);
            record_txn_seq_cov(1'b1);

            if (wait_gap_after) begin
                @(posedge clk); #1;
            end
        end
    endtask

    // Read burst supporting continuous drain, periodic backpressure, or random backpressure
    task exec_rd_burst;
        input integer base_addr;
        input integer beats;
        input integer bp_mode; // 0=always ready, 1=every 4th, 2=random, 3=stall-then-drain
        integer recvd, wait_cnt, rval;
        begin
            recvd    = 0;
            wait_cnt = 0;

            @(negedge clk);
            cmd_valid     = 1'b1;
            cmd_is_write  = 1'b0;
            cmd_addr      = base_addr[ADDR_WIDTH-1:0];
            cmd_len       = (beats - 1);
            rd_data_ready = 1'b0;
            @(posedge clk); #1;
            @(negedge clk);
            cmd_valid     = 1'b0;

            while (((recvd < beats) || busy) && !burst_error && wait_cnt < 1500) begin
                case (bp_mode)
                    0: rd_data_ready = 1'b1;
                    1: rd_data_ready = ((wait_cnt % 4) == 0);
                    2: begin
                        rval = $random(seed);
                        rd_data_ready = ((rval & 3) != 0); // 75% ready, 25% stall
                    end
                    3: rd_data_ready = (wait_cnt > (FIFO_DEPTH * (READ_LATENCY + 6) + 20)) && ((wait_cnt % 2) == 0);
                    default: rd_data_ready = 1'b1;
                endcase
                @(posedge clk);
                if (rd_data_valid && rd_data_ready) begin
                    check_val(rd_data, get_ref_word(base_addr + recvd), "RD beat matches golden ref");
                    recvd = recvd + 1;
                end
                #1;
                @(negedge clk);
                wait_cnt = wait_cnt + 1;
            end

            rd_data_ready = 1'b0;
            check_bit(burst_error,   1'b0,  "RD no burst_error");
            check_val(recvd,         beats, "RD exact beats received");
            check_bit(rd_data_valid, 1'b0,  "RD valid low after drain");

            record_len_cov(beats);
            record_addr_cov(base_addr, beats);
            record_txn_seq_cov(1'b0);
        end
    endtask

    task exec_expect_error;
        input                   is_wr;
        input integer           base_addr;
        input integer           len_enc;
        input [2:0]             exp_err;
        input [383:0]           label;
        integer wait_cnt;
        begin
            @(negedge clk);
            cmd_valid    = 1'b1;
            cmd_is_write = is_wr;
            cmd_addr     = base_addr[ADDR_WIDTH-1:0];
            cmd_len      = len_enc[BURST_LEN_W-1:0];
            @(posedge clk); #1;
            @(negedge clk);
            cmd_valid    = 1'b0;

            wait_cnt = 0;
            while (!burst_error && !burst_done && wait_cnt < 40) begin
                @(posedge clk); #1;
                wait_cnt = wait_cnt + 1;
            end

            check_bit (burst_error, 1'b1,    label);
            check_code(error_code,  exp_err, "ERR code match");
            check_bit (burst_done,  1'b0,    "ERR no burst_done");
            check_bit (sram_we,     1'b0,    "ERR sram_we=0");
            check_bit (sram_re,     1'b0,    "ERR sram_re=0");

            case (exp_err)
                ERR_ADDR_OOR:       cov_err_oor   = cov_err_oor + 1;
                ERR_BURST_BOUNDARY: cov_err_bnd   = cov_err_bnd + 1;
                ERR_BURST_LEN:      cov_err_len   = cov_err_len + 1;
                ERR_PROTOCOL:       cov_err_proto = cov_err_proto + 1;
                default: ;
            endcase

            @(posedge clk); #1;
            check_bit(burst_error, 1'b0, "ERR pulse clears");
            check_bit(cmd_ready,   1'b1, "ERR recovers cmd_ready=1");
            last_was_err = 1'b1;
        end
    endtask

    // ------------------------------------------------------------------------
    // Verify Entire Memory Against Golden Reference (used after reset/stress)
    // ------------------------------------------------------------------------
    task verify_region;
        input integer start_addr;
        input integer count;
        integer rem, cur, chunk;
        begin
            cur = start_addr;
            rem = count;
            while (rem > 0) begin
                chunk = (rem > MAX_BURST_LEN) ? MAX_BURST_LEN : rem;
                exec_rd_burst(cur, chunk, 0);
                cur = cur + chunk;
                rem = rem - chunk;
            end
        end
    endtask

    // ------------------------------------------------------------------------
    // Main Verification Flow
    // ------------------------------------------------------------------------
    integer t, r_pick, r_len, r_addr, r_is_wr, r_bp, r_wdelay, r_gap, r_rst_cyc;
    integer committed_before_rst, old_word_check_addr;
    integer wait_cnt;
    integer rand_txns_done, rand_resets_done, rand_errs_done;
    reg [DATA_WIDTH-1:0] saved_old_mem [0:15];
    reg                  have_saved;
    real                 cov_pct;

    initial begin
        // Init
        rst                    = 1'b1;
        cmd_valid              = 1'b0;
        cmd_is_write           = 1'b0;
        cmd_addr               = 0;
        cmd_len                = 0;
        wr_data_valid          = 1'b0;
        wr_data                = 0;
        wr_strb                = 0;
        rd_data_ready          = 1'b0;
        cyc                    = 0;
        seed                   = SEED_INIT;
        total_tests            = 0;
        pass_count             = 0;
        fail_count             = 0;
        assert_fail_count      = 0;
        committed_sram_writes  = 0;
        total_sram_reads       = 0;
        active_wr_commits      = 0;
        wr_q_head              = 0;
        wr_q_tail              = 0;
        wr_q_count             = 0;
        mon_active             = 1'b0;
        mon_is_wr              = 1'b0;
        mon_base_addr          = 0;
        mon_exp_beats          = 0;
        mon_wr_beats_seen      = 0;
        mon_rd_beats_seen      = 0;
        mon_expect_reject      = 1'b0;
        mon_got_term           = 1'b0;
        prev_rd_stall          = 1'b0;
        prev_rd_data           = 0;
        prev_cmd_valid_blocked = 1'b0;
        prev_burst_state       = 0;
        check_wr_align         = 1'b1;
        has_prev_txn           = 1'b0;
        prev_txn_is_wr         = 1'b0;
        last_was_err           = 1'b0;
        last_was_rst           = 1'b0;
        rand_txns_done         = 0;
        rand_resets_done       = 0;
        rand_errs_done         = 0;

        cov_wr_txn = 0; cov_rd_txn = 0;
        cov_len_1 = 0; cov_len_2 = 0; cov_len_4 = 0; cov_len_8 = 0; cov_len_16 = 0; cov_len_other = 0;
        cov_addr_zero = 0; cov_addr_one = 0; cov_addr_last = 0; cov_addr_end_mem = 0;
        cov_strb_zero = 0; cov_strb_all = 0; cov_strb_single = 0; cov_strb_mixed = 0;
        cov_wr_fifo_full = 0; cov_wr_fifo_empty = 0; cov_rd_fifo_full = 0; cov_rd_fifo_empty = 0;
        cov_rd_bp_cyc = 0; cov_wr_bp_cyc = 0; cov_rd_valid_hold_cyc = 0;
        cov_rst_idle = 0; cov_rst_active_wr = 0; cov_rst_active_rd = 0;
        cov_err_oor = 0; cov_err_bnd = 0; cov_err_len = 0; cov_err_proto = 0;
        cov_rec_after_err = 0; cov_rec_after_rst = 0;
        cov_seq_ww = 0; cov_seq_rr = 0; cov_seq_wr = 0; cov_seq_rw = 0;
        cov_fsm_states = 8'h00; cov_burst_states = 8'h00;

        for (i = 0; i < (MEM_DEPTH * BYTE_EN_W); i = i + 1) ref_bytes[i] = 8'h00;

        $display("================================================================================");
        $display("  STAGE 7 ADVANCED VERIFICATION");
        $display("  CONFIG: DATA=%0d ADDR=%0d DEPTH=%0d LAT=%0d FIFO=%0d ARB=%0d SEED=0x%08h",
                 DATA_WIDTH, ADDR_WIDTH, MEM_DEPTH, READ_LATENCY, FIFO_DEPTH, ARB_MODE, SEED_INIT);
        $display("================================================================================");

        // Reset
        do_reset(3);
        check_bit(cmd_ready,     1'b1, "Post-reset cmd_ready=1");
        check_bit(busy,          1'b0, "Post-reset busy=0");
        check_bit(wr_fifo_empty, 1'b1, "Post-reset wr_fifo_empty=1");
        check_bit(rd_fifo_empty, 1'b1, "Post-reset rd_fifo_empty=1");
        check_bit(rd_data_valid, 1'b0, "Post-reset rd_data_valid=0");

        // ====================================================================
        // PART A: DIRECTED VERIFICATION (20 Categories)
        // ====================================================================
        $display("--- PART A: DIRECTED TESTS ---");

        // D1: Single-beat write/read
        pat_data[0] = {DATA_WIDTH{1'b1}} ^ 8'h5A;
        pat_strb[0] = {BYTE_EN_W{1'b1}};
        exec_wr_burst_pat(0, 1, 1'b0, 0, 1'b1);
        exec_rd_burst(0, 1, 0);

        // D2 & D19 & D20: Burst lengths 1, 2, 4, 8, 16 + consecutive + simultaneous cmd+data
        for (i = 0; i < 16; i = i + 1) begin
            pat_data[i] = rand_word(i);
            pat_strb[i] = {BYTE_EN_W{1'b1}};
        end
        exec_wr_burst_pat(1,  2,  1'b1, 0, 1'b0); // simul cmd+data, len=2, consecutive
        exec_wr_burst_pat(4,  4,  1'b1, 0, 1'b0); // simul cmd+data, len=4
        exec_wr_burst_pat(8,  8,  1'b0, 0, 1'b0); // len=8
        exec_wr_burst_pat(16, 16, 1'b1, 0, 1'b1); // simul cmd+data, len=16

        // D3: Back-to-back read bursts
        exec_rd_burst(1,  2,  0);
        exec_rd_burst(4,  4,  0);
        exec_rd_burst(8,  8,  0);
        exec_rd_burst(16, 16, 0);

        // D4 & D5: Back-to-back write bursts & alternating R/W bursts
        for (i = 0; i < 4; i = i + 1) begin
            pat_data[i] = rand_word(i);
            pat_strb[i] = {BYTE_EN_W{1'b1}};
        end
        exec_wr_burst_pat(0, 4, 1'b0, 0, 1'b0);
        exec_wr_burst_pat(4, 4, 1'b0, 0, 1'b0);
        exec_rd_burst(0, 4, 0);
        exec_wr_burst_pat(8, 4, 1'b1, 0, 1'b0);
        exec_rd_burst(4, 4, 0);
        exec_rd_burst(8, 4, 0);

        // D6: Partial-byte writes (each single byte lane, mixed mask, zero-strobe no-op)
        for (i = 0; i < BYTE_EN_W; i = i + 1) begin
            pat_data[i] = {DATA_WIDTH{1'b1}};
            pat_strb[i] = {{(BYTE_EN_W-1){1'b0}}, 1'b1} << i;
        end
        exec_wr_burst_pat(0, BYTE_EN_W, 1'b0, 0, 1'b1);
        exec_rd_burst(0, BYTE_EN_W, 0);

        // Zero-strobe no-op + mixed mask
        pat_data[0] = {DATA_WIDTH{1'b1}}; pat_strb[0] = {BYTE_EN_W{1'b0}};
        pat_data[1] = rand_word(0);       pat_strb[1] = rand_strobe(3);
        exec_wr_burst_pat(0, 2, 1'b0, 0, 1'b1);
        exec_rd_burst(0, 2, 0);

        // D7: All-zero and all-one data
        pat_data[0] = {DATA_WIDTH{1'b0}}; pat_strb[0] = {BYTE_EN_W{1'b1}};
        pat_data[1] = {DATA_WIDTH{1'b1}}; pat_strb[1] = {BYTE_EN_W{1'b1}};
        exec_wr_burst_pat(2, 2, 1'b0, 0, 1'b1);
        exec_rd_burst(2, 2, 0);

        // D8: Walking-one and walking-zero data patterns across full DATA_WIDTH
        for (i = 0; i < DATA_WIDTH; i = i + 16) begin
            for (j = 0; j < 16 && (i + j) < DATA_WIDTH; j = j + 1) begin
                pat_data[j] = ({{(DATA_WIDTH-1){1'b0}}, 1'b1} << (i + j));
                pat_strb[j] = {BYTE_EN_W{1'b1}};
            end
            exec_wr_burst_pat(0, (i + 16 <= DATA_WIDTH) ? 16 : (DATA_WIDTH - i), 1'b0, 0, 1'b1);
            exec_rd_burst    (0, (i + 16 <= DATA_WIDTH) ? 16 : (DATA_WIDTH - i), 0);
        end
        for (i = 0; i < DATA_WIDTH; i = i + 16) begin
            for (j = 0; j < 16 && (i + j) < DATA_WIDTH; j = j + 1) begin
                pat_data[j] = ~({{(DATA_WIDTH-1){1'b0}}, 1'b1} << (i + j));
                pat_strb[j] = {BYTE_EN_W{1'b1}};
            end
            exec_wr_burst_pat(0, (i + 16 <= DATA_WIDTH) ? 16 : (DATA_WIDTH - i), 1'b0, 0, 1'b1);
            exec_rd_burst    (0, (i + 16 <= DATA_WIDTH) ? 16 : (DATA_WIDTH - i), 0);
        end

        // D9: Address boundary conditions (last valid word & burst ending at MEM_DEPTH)
        pat_data[0] = rand_word(1); pat_strb[0] = {BYTE_EN_W{1'b1}};
        exec_wr_burst_pat(MEM_DEPTH - 1, 1, 1'b0, 0, 1'b1);
        exec_rd_burst    (MEM_DEPTH - 1, 1, 0);
        for (i = 0; i < 4; i = i + 1) begin
            pat_data[i] = rand_word(i); pat_strb[i] = {BYTE_EN_W{1'b1}};
        end
        exec_wr_burst_pat(MEM_DEPTH - 4, 4, 1'b0, 0, 1'b1);
        exec_rd_burst    (MEM_DEPTH - 4, 4, 0);

        // D10, D11, D12, D18: Invalid length, invalid addr, boundary crossing + recovery
        exec_expect_error(1'b1, 0,             MAX_BURST_LEN,     ERR_BURST_LEN,      "D10 ERR_BURST_LEN len=MAX");
        exec_expect_error(1'b0, 0,             (1<<BURST_LEN_W)-1, ERR_BURST_LEN,     "D10 ERR_BURST_LEN len=max_field");
        if (MEM_DEPTH < (1 << ADDR_WIDTH)) begin
            exec_expect_error(1'b1, MEM_DEPTH, 0, ERR_ADDR_OOR, "D11 ERR_ADDR_OOR WR");
            exec_expect_error(1'b0, MEM_DEPTH, 0, ERR_ADDR_OOR, "D11 ERR_ADDR_OOR RD");
        end
        exec_expect_error(1'b1, MEM_DEPTH - 1, 1, ERR_BURST_BOUNDARY, "D12 ERR_BURST_BOUNDARY WR last+2");
        exec_expect_error(1'b0, MEM_DEPTH - 2, 3, ERR_BURST_BOUNDARY, "D12 ERR_BURST_BOUNDARY RD");
        // Verify recovery after errors
        pat_data[0] = rand_word(9); pat_strb[0] = {BYTE_EN_W{1'b1}};
        exec_wr_burst_pat(MEM_DEPTH - 1, 1, 1'b0, 0, 1'b1);
        exec_rd_burst    (MEM_DEPTH - 1, 1, 0);

        // D13: Read FIFO backpressure (stall until rd_fifo_full + FSM pauses, then drain)
        exec_rd_burst(0, 16, 3);
        exec_rd_burst(0, 16, 1);

        // D13b: Delayed beat-0 write (forces FSM to enter ST_WR_WAIT_DATA while wr_fifo_empty)
        @(negedge clk);
        cmd_valid     = 1'b1;
        cmd_is_write  = 1'b1;
        cmd_addr      = 12;
        cmd_len       = 0;
        wr_data_valid = 1'b0;
        @(posedge clk); #1;
        @(negedge clk);
        cmd_valid     = 1'b0;
        repeat (4) @(posedge clk); #1;
        @(negedge clk);
        wr_data_valid = 1'b1;
        wr_data       = rand_word(77);
        wr_strb       = {BYTE_EN_W{1'b1}};
        @(posedge clk); #1;
        @(negedge clk);
        wr_data_valid = 1'b0;
        wait_cnt      = 0;
        while (!burst_done && !burst_error && wait_cnt < 50) begin
            @(posedge clk); #1;
            wait_cnt = wait_cnt + 1;
        end
        check_bit(burst_done, 1'b1, "D13b delayed-data WR burst_done");
        @(posedge clk); #1;
        exec_rd_burst(12, 1, 0);

        // D14: Write FIFO backpressure (fill wr_fifo_full, verify wr_data_ready==0, drain)
        for (i = 0; i < FIFO_DEPTH; i = i + 1) begin
            @(negedge clk);
            wr_data_valid = 1'b1;
            wr_data       = rand_word(i);
            wr_strb       = {BYTE_EN_W{1'b1}};
            @(posedge clk); #1;
        end
        @(negedge clk);
        wr_data_valid = 1'b0;
        check_bit(wr_fifo_full,  1'b1, "D14 WR FIFO full");
        check_bit(wr_data_ready, 1'b0, "D14 wr_data_ready=0 under backpressure");
        // Issue write burst to drain preloaded beats
        @(negedge clk);
        cmd_valid    = 1'b1;
        cmd_is_write = 1'b1;
        cmd_addr     = 20;
        cmd_len      = FIFO_DEPTH - 1;
        @(posedge clk); #1;
        @(negedge clk);
        cmd_valid    = 1'b0;
        wait_cnt     = 0;
        while (!burst_done && !burst_error && wait_cnt < 400) begin
            @(posedge clk); #1;
            wait_cnt = wait_cnt + 1;
        end
        check_bit(burst_done,    1'b1, "D14 preloaded WR burst_done");
        check_bit(wr_fifo_empty, 1'b1, "D14 WR FIFO drained empty");
        @(posedge clk); #1;
        exec_rd_burst(20, FIFO_DEPTH, 0);

        // D15: Reset during ACTIVE WRITE BURST (investigate committed vs. aborted!)
        $display("--- RESET & ERROR-RECOVERY INVESTIGATION ---");
        for (i = 0; i < 12; i = i + 1) begin
            saved_old_mem[i] = get_ref_word(20 + i);
            pat_data[i]      = ~saved_old_mem[i]; // guaranteed distinct from old
            pat_strb[i]      = {BYTE_EN_W{1'b1}};
        end
        active_wr_commits = 0;
        // Preload FIFO_DEPTH beats first so writes begin immediately
        for (i = 0; i < FIFO_DEPTH && i < 12; i = i + 1) begin
            @(negedge clk);
            wr_data_valid = 1'b1;
            wr_data       = pat_data[i];
            wr_strb       = pat_strb[i];
            @(posedge clk); #1;
        end
        @(negedge clk);
        wr_data_valid = 1'b0;
        cmd_valid     = 1'b1;
        cmd_is_write  = 1'b1;
        cmd_addr      = 20;
        cmd_len       = 11;
        @(posedge clk); #1;
        @(negedge clk);
        cmd_valid     = 1'b0;
        wait_cnt      = 0;
        while (active_wr_commits < 3 && wait_cnt < 100) begin
            @(posedge clk); #1;
            wait_cnt = wait_cnt + 1;
        end
        committed_before_rst = active_wr_commits;
        check_bit(busy, 1'b1, "D15 WR active before mid-burst reset");
        do_reset(2);
        check_bit(busy,          1'b0, "D15 post-reset busy=0");
        check_bit(wr_fifo_empty, 1'b1, "D15 post-reset wr_fifo_empty=1");
        check_bit(cmd_ready,     1'b1, "D15 post-reset cmd_ready=1");
        // Verify exact committed vs. aborted boundary in SRAM!
        $display("  [INVESTIGATION D15] WR beats committed before rst=%0d / 12 (rest aborted)", committed_before_rst);
        exec_rd_burst(20, 12, 0);

        // D16: Reset during ACTIVE READ BURST (unread words sitting in u_rd_fifo!)
        @(negedge clk);
        cmd_valid     = 1'b1;
        cmd_is_write  = 1'b0;
        cmd_addr      = 20;
        cmd_len       = 7;
        rd_data_ready = 1'b0;
        @(posedge clk); #1;
        @(negedge clk);
        cmd_valid     = 1'b0;
        // Wait until BOTH rd_out_valid_r AND u_rd_fifo hold unread beats!
        wait_cnt = 0;
        while (!(!rd_fifo_empty && rd_data_valid) && wait_cnt < 200) begin
            @(posedge clk); #1;
            wait_cnt = wait_cnt + 1;
        end
        check_bit(rd_data_valid, 1'b1, "D16 output reg holds unread beat 0 before rst");
        check_bit(rd_fifo_empty, 1'b0, "D16 RD FIFO holds unread beat 1+ before rst");
        check_bit(busy,          1'b1, "D16 RD active before mid-burst reset");
        do_reset(2);
        check_bit(rd_fifo_empty, 1'b1, "D16 post-reset rd_fifo_empty=1 (flushed)");
        check_bit(rd_data_valid, 1'b0, "D16 post-reset rd_data_valid=0 (no stale)");
        check_bit(busy,          1'b0, "D16 post-reset busy=0");
        exec_rd_burst(20, 8, 0);

        // D17: Error during ACTIVE MULTI-BEAT READ BURST (inject ERR_PROTOCOL)
        @(negedge clk);
        cmd_valid     = 1'b1;
        cmd_is_write  = 1'b0;
        cmd_addr      = 20;
        cmd_len       = 7;
        rd_data_ready = 1'b0; // intentionally leave beat 0 unread in u_rd_fifo
        @(posedge clk); #1;
        @(negedge clk);
        cmd_valid     = 1'b0;
        wait_cnt      = 0;
        while (!((beats_completed == 1) && (fsm_state == FSM_ST_RD_WAIT_LAT)) && wait_cnt < 100) begin
            @(posedge clk); #1;
            wait_cnt = wait_cnt + 1;
        end
        // Inject 1-cycle sram_addr_err into FSM during active beat 1 wait
        force dut.sram_addr_err = 1'b1;
        @(posedge clk); #1;
        release dut.sram_addr_err;
        wait_cnt = 0;
        while (!burst_error && wait_cnt < 20) begin
            @(posedge clk); #1;
            wait_cnt = wait_cnt + 1;
        end
        check_bit (burst_error,   1'b1,         "D17 mid-burst ERR_PROTOCOL asserted");
        check_code(error_code,    ERR_PROTOCOL, "D17 error_code == ERR_PROTOCOL");
        check_val (beats_completed, 1,          "D17 stopped at beat 1 (no further beats)");
        // Note: Beat 0 is already popped from u_rd_fifo into the rd_out_valid_r output stage!
        check_bit (rd_data_valid, 1'b1,         "D17 unread beat 0 held in rd_out_valid_r (no auto-flush)");
        check_bit (rd_fifo_empty, 1'b1,         "D17 u_rd_fifo empty after beat 0 popped to output stage");
        cov_err_proto = cov_err_proto + 1;
        @(posedge clk); #1;
        check_bit (cmd_ready,     1'b1,         "D17 burst engine auto-recovers cmd_ready=1");
        // Documented recovery: sync rst clears stale beat 0 before next read burst
        do_reset(2);
        check_bit (rd_data_valid, 1'b0,         "D17 sync rst clears stale rd_out_valid_r");
        check_bit (rd_fifo_empty, 1'b1,         "D17 sync rst keeps u_rd_fifo empty");
        last_was_err = 1'b1;
        exec_rd_burst(20, 8, 0);

        // ====================================================================
        // PART B: CONSTRAINED-RANDOM VERIFICATION (NUM_RAND_TXNS transactions)
        // ====================================================================
        $display("--- PART B: CONSTRAINED-RANDOM (%0d txns, seed=0x%08h) ---", NUM_RAND_TXNS, SEED_INIT);

        for (t = 0; t < NUM_RAND_TXNS; t = t + 1) begin
            r_pick = $random(seed);
            r_pick = (r_pick < 0 ? -r_pick : r_pick) % 100;

            if (r_pick < 8) begin
                // 8%: random illegal command + auto-recovery
                r_is_wr = ($random(seed) & 1);
                if (r_pick < 3) begin
                    exec_expect_error(r_is_wr[0], 0, MAX_BURST_LEN + (r_pick % 3), ERR_BURST_LEN, "RND ERR_BURST_LEN");
                end else if (r_pick < 5 && (MEM_DEPTH < (1 << ADDR_WIDTH))) begin
                    exec_expect_error(r_is_wr[0], MEM_DEPTH + (r_pick % 2), 0, ERR_ADDR_OOR, "RND ERR_ADDR_OOR");
                end else begin
                    exec_expect_error(r_is_wr[0], MEM_DEPTH - 2, 3, ERR_BURST_BOUNDARY, "RND ERR_BURST_BOUNDARY");
                end
                rand_errs_done = rand_errs_done + 1;
            end else if (r_pick < 14) begin
                // 6%: random reset insertion (either idle or mid-active burst)
                if (r_pick < 11) begin
                    do_reset(2); // idle safe reset
                end else begin
                    // Active mid-burst reset (alternate WR / RD)
                    r_is_wr = (t & 1);
                    r_addr  = ($random(seed) & 32'h7FFF_FFFF) % (MEM_DEPTH - 8);
                    r_len   = 8;
                    if (r_is_wr) begin
                        for (i = 0; i < r_len; i = i + 1) begin
                            pat_data[i] = rand_word(i);
                            pat_strb[i] = rand_strobe(3);
                        end
                        for (i = 0; i < FIFO_DEPTH && i < r_len; i = i + 1) begin
                            @(negedge clk);
                            wr_data_valid = 1'b1;
                            wr_data       = pat_data[i];
                            wr_strb       = pat_strb[i];
                            @(posedge clk); #1;
                        end
                        @(negedge clk);
                        wr_data_valid = 1'b0;
                        cmd_valid     = 1'b1;
                        cmd_is_write  = 1'b1;
                        cmd_addr      = r_addr[ADDR_WIDTH-1:0];
                        cmd_len       = r_len - 1;
                        @(posedge clk); #1;
                        @(negedge clk);
                        cmd_valid     = 1'b0;
                        r_rst_cyc     = 2 + (($random(seed) & 32'h7FFF_FFFF) % 8);
                        repeat (r_rst_cyc) @(posedge clk); #1;
                        do_reset(2);
                    end else begin
                        @(negedge clk);
                        cmd_valid     = 1'b1;
                        cmd_is_write  = 1'b0;
                        cmd_addr      = r_addr[ADDR_WIDTH-1:0];
                        cmd_len       = r_len - 1;
                        rd_data_ready = 1'b0;
                        @(posedge clk); #1;
                        @(negedge clk);
                        cmd_valid     = 1'b0;
                        r_rst_cyc     = 2 + (($random(seed) & 32'h7FFF_FFFF) % 10);
                        repeat (r_rst_cyc) @(posedge clk); #1;
                        do_reset(2);
                    end
                end
                rand_resets_done = rand_resets_done + 1;
            end else begin
                // 86%: legal random write or read burst
                r_is_wr = ($random(seed) & 1);
                r_len   = (($random(seed) & 32'h7FFF_FFFF) % MAX_BURST_LEN) + 1;
                r_addr  = ($random(seed) & 32'h7FFF_FFFF) % (MEM_DEPTH - r_len + 1);
                r_gap   = ($random(seed) & 32'h7FFF_FFFF) % 4;

                if (r_is_wr) begin
                    r_wdelay = ($random(seed) & 32'h7FFF_FFFF) % 3;
                    for (i = 0; i < r_len; i = i + 1) begin
                        pat_data[i] = rand_word(i);
                        pat_strb[i] = rand_strobe(($random(seed) & 32'h7FFF_FFFF) % 4);
                    end
                    exec_wr_burst_pat(r_addr, r_len, ($random(seed) & 1), r_wdelay, (r_gap > 0));
                end else begin
                    r_bp = ($random(seed) & 32'h7FFF_FFFF) % 3;
                    exec_rd_burst(r_addr, r_len, r_bp);
                end

                if (r_gap > 1) repeat (r_gap - 1) @(posedge clk);
                rand_txns_done = rand_txns_done + 1;
            end
        end

        // Final full-memory sweep against independent golden reference!
        $display("--- FINAL FULL-MEMORY INTEGRITY SWEEP (%0d words) ---", MEM_DEPTH);
        verify_region(0, MEM_DEPTH);

        // --------------------------------------------------------------------
        // Compute Honest Functional Coverage Summary
        // --------------------------------------------------------------------
        cov_bins_total = 0;
        cov_bins_hit   = 0;

        // Applicable bins (ERR_ADDR_OOR excluded only if MEM_DEPTH == 2^ADDR_WIDTH)
        cov_bins_total = cov_bins_total + 1; if (cov_wr_txn > 0) cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_rd_txn > 0) cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_len_1 > 0)  cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_len_2 > 0)  cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_len_4 > 0)  cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_len_8 > 0)  cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_len_16 > 0) cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_addr_zero > 0)    cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_addr_one > 0)     cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_addr_last > 0)    cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_addr_end_mem > 0) cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_strb_zero > 0)    cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_strb_all > 0)     cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_strb_single > 0)  cov_bins_hit = cov_bins_hit + 1;
        if (BYTE_EN_W > 2) begin
            cov_bins_total = cov_bins_total + 1; if (cov_strb_mixed > 0) cov_bins_hit = cov_bins_hit + 1;
        end
        cov_bins_total = cov_bins_total + 1; if (cov_wr_fifo_full > 0)  cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_wr_fifo_empty > 0) cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_rd_fifo_full > 0)  cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_rd_fifo_empty > 0) cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_rd_bp_cyc > 0)     cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_wr_bp_cyc > 0)     cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_rd_valid_hold_cyc > 0) cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_rst_idle > 0)      cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_rst_active_wr > 0) cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_rst_active_rd > 0) cov_bins_hit = cov_bins_hit + 1;
        if (MEM_DEPTH < (1 << ADDR_WIDTH)) begin
            cov_bins_total = cov_bins_total + 1; if (cov_err_oor > 0) cov_bins_hit = cov_bins_hit + 1;
        end
        cov_bins_total = cov_bins_total + 1; if (cov_err_bnd > 0)       cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_err_len > 0)       cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_err_proto > 0)     cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_rec_after_err > 0) cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_rec_after_rst > 0) cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_seq_ww > 0)        cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_seq_rr > 0)        cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_seq_wr > 0)        cov_bins_hit = cov_bins_hit + 1;
        cov_bins_total = cov_bins_total + 1; if (cov_seq_rw > 0)        cov_bins_hit = cov_bins_hit + 1;

        cov_pct = (100.0 * cov_bins_hit) / cov_bins_total;

        $display("================================================================================");
        $display("  COVERAGE | Bins=%0d/%0d (%.1f%%) | FSM_mask=0x%02h BST_mask=0x%02h",
                 cov_bins_hit, cov_bins_total, cov_pct, cov_fsm_states, cov_burst_states);
        $display("  COV_TXN  | WR=%0d RD=%0d | RND_TXN=%0d RND_ERR=%0d RND_RST=%0d | SRAM_WR=%0d SRAM_RD=%0d",
                 cov_wr_txn, cov_rd_txn, rand_txns_done, rand_errs_done, rand_resets_done,
                 committed_sram_writes, total_sram_reads);
        $display("  COV_LEN  | L1=%0d L2=%0d L4=%0d L8=%0d L16=%0d OTHER=%0d",
                 cov_len_1, cov_len_2, cov_len_4, cov_len_8, cov_len_16, cov_len_other);
        $display("  COV_ADDR | Z0=%0d Z1=%0d LAST=%0d END_MEM=%0d",
                 cov_addr_zero, cov_addr_one, cov_addr_last, cov_addr_end_mem);
        $display("  COV_STRB | ZERO=%0d ALL=%0d SINGLE=%0d MIXED=%0d",
                 cov_strb_zero, cov_strb_all, cov_strb_single, cov_strb_mixed);
        $display("  COV_FIFO | WRF=%0d WRE=%0d RDF=%0d RDE=%0d | RD_BP=%0d WR_BP=%0d RD_HOLD=%0d",
                 cov_wr_fifo_full, cov_wr_fifo_empty, cov_rd_fifo_full, cov_rd_fifo_empty,
                 cov_rd_bp_cyc, cov_wr_bp_cyc, cov_rd_valid_hold_cyc);
        $display("  COV_RST  | IDLE=%0d ACT_WR=%0d ACT_RD=%0d | REC_ERR=%0d REC_RST=%0d",
                 cov_rst_idle, cov_rst_active_wr, cov_rst_active_rd, cov_rec_after_err, cov_rec_after_rst);
        $display("  COV_ERR  | OOR=%0d BND=%0d LEN=%0d PROTO=%0d",
                 cov_err_oor, cov_err_bnd, cov_err_len, cov_err_proto);
        $display("  COV_SEQ  | WW=%0d RR=%0d WR=%0d RW=%0d",
                 cov_seq_ww, cov_seq_rr, cov_seq_wr, cov_seq_rw);
        $display("  SUMMARY  | DATA=%0d DEPTH=%0d LAT=%0d SEED=0x%08h | Total=%0d Passed=%0d Failed=%0d AssertFail=%0d | %0s",
                 DATA_WIDTH, MEM_DEPTH, READ_LATENCY, SEED_INIT,
                 total_tests, pass_count, fail_count, assert_fail_count,
                 (fail_count == 0 && assert_fail_count == 0) ? "PASS" : "FAIL");
        $display("================================================================================");

        if (fail_count != 0 || assert_fail_count != 0) begin
            $fatal(1, "STAGE 7 ADVANCED VERIFICATION FAILED (fail=%0d assert=%0d)", fail_count, assert_fail_count);
        end
        $finish;
    end

endmodule
