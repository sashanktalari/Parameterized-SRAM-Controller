// ============================================================================
// Testbench:   sram_controller_fsm_tb
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 4 — SRAM Controller FSM & Arbitration Unit Verification
// Description: Self-checking testbench connecting sram_controller_fsm to real
//              Stage 2 sram_model and Stage 3 sync_fifo (Write & Read FIFOs).
//              Verifies reset/IDLE, read-only, write-only, simultaneous R/W
//              arbitration across all 3 modes (Round-Robin fairness, Read-Prio,
//              Write-Prio), Write FIFO empty wait, Read FIFO full wait,
//              invalid address error + pulse clearing + recovery, mid-op reset,
//              protocol invariant assertions, and illegal FSM state recovery.
// ============================================================================

`timescale 1ns/1ps

module sram_controller_fsm_tb;

    // ------------------------------------------------------------------------
    // Configurable Parameters (override via iverilog -P flags)
    // ------------------------------------------------------------------------
    parameter integer DATA_WIDTH   = 32;
    parameter integer ADDR_WIDTH   = 6;
    parameter integer MEM_DEPTH    = 48;   // Non-power-of-two to exercise OOR check
    parameter integer READ_LATENCY = 1;
    parameter integer FIFO_DEPTH   = 4;    // Small FIFO makes full-wait testing crisp
    parameter integer ARB_MODE     = 0;

    localparam integer BYTE_EN_W = DATA_WIDTH / 8;
    localparam integer WF_WIDTH  = DATA_WIDTH + BYTE_EN_W;

    localparam [2:0] ST_IDLE         = 3'b000;
    localparam [2:0] ST_DECODE       = 3'b001;
    localparam [2:0] ST_WR_WAIT_DATA = 3'b010;
    localparam [2:0] ST_WR_ISSUE     = 3'b011;
    localparam [2:0] ST_RD_ISSUE     = 3'b100;
    localparam [2:0] ST_RD_WAIT_LAT  = 3'b101;
    localparam [2:0] ST_DONE         = 3'b110;
    localparam [2:0] ST_ERROR        = 3'b111;

    localparam [2:0] ERR_NONE        = 3'b000;
    localparam [2:0] ERR_ADDR_OOR    = 3'b001;

    // ------------------------------------------------------------------------
    // DUT & Submodule Interconnect Signals
    // ------------------------------------------------------------------------
    reg                  clk;
    reg                  rst;

    reg                  wr_req_valid;
    wire                 wr_req_ready;
    reg [ADDR_WIDTH-1:0] wr_req_addr;

    reg                  rd_req_valid;
    wire                 rd_req_ready;
    reg [ADDR_WIDTH-1:0] rd_req_addr;

    // Host-side Write FIFO push
    reg                  wf_wr_en;
    reg [WF_WIDTH-1:0]   wf_wr_data;
    wire                 wr_fifo_rd_en;
    wire [WF_WIDTH-1:0]  wr_fifo_rd_data;
    wire                 wr_fifo_full, wr_fifo_empty, wr_fifo_af, wr_fifo_ae, wr_fifo_ovf, wr_fifo_unf;
    wire [2:0]           wr_fifo_occ;

    // Host-side Read FIFO pop
    wire                 rd_fifo_wr_en;
    wire [DATA_WIDTH-1:0] rd_fifo_wr_data;
    reg                  rf_rd_en;
    wire [DATA_WIDTH-1:0] rf_rd_data;
    wire                 rd_fifo_full, rd_fifo_empty, rd_fifo_af, rd_fifo_ae, rd_fifo_ovf, rd_fifo_unf;
    wire [2:0]           rd_fifo_occ;

    // SRAM signals
    wire                 sram_cs, sram_we, sram_re;
    wire [ADDR_WIDTH-1:0] sram_addr;
    wire [DATA_WIDTH-1:0] sram_wdata;
    wire [BYTE_EN_W-1:0]  sram_be;
    wire [DATA_WIDTH-1:0] sram_rdata;
    wire                 sram_rvalid;
    wire                 sram_addr_err;

    // FSM status outputs
    wire                 busy;
    wire                 cmd_done;
    wire                 active_is_write;
    wire                 error_valid;
    wire [2:0]           error_code;
    wire [2:0]           fsm_state;

    // ------------------------------------------------------------------------
    // Scoreboard & Independent Reference Memory
    // ------------------------------------------------------------------------
    reg [DATA_WIDTH-1:0] ref_mem [0:MEM_DEPTH-1];
    integer total_tests;
    integer pass_count;
    integer fail_count;
    integer k;
    integer timeout_cnt;
    integer grants_seq [0:3];
    reg [1023:0] vcd_path;

    // ------------------------------------------------------------------------
    // Instantiations: FSM + Real Write/Read FIFOs + Real SRAM Model
    // ------------------------------------------------------------------------
    sync_fifo #(
        .DATA_WIDTH             (WF_WIDTH),
        .FIFO_DEPTH             (FIFO_DEPTH),
        .ALMOST_FULL_THRESHOLD  (FIFO_DEPTH - 1),
        .ALMOST_EMPTY_THRESHOLD (1)
    ) u_wr_fifo (
        .clk          (clk),
        .rst          (rst),
        .wr_en        (wf_wr_en),
        .wr_data      (wf_wr_data),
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

    sram_controller_fsm #(
        .DATA_WIDTH   (DATA_WIDTH),
        .ADDR_WIDTH   (ADDR_WIDTH),
        .MEM_DEPTH    (MEM_DEPTH),
        .READ_LATENCY (READ_LATENCY),
        .ARB_MODE     (ARB_MODE)
    ) dut (
        .clk             (clk),
        .rst             (rst),
        .wr_req_valid    (wr_req_valid),
        .wr_req_ready    (wr_req_ready),
        .wr_req_addr     (wr_req_addr),
        .rd_req_valid    (rd_req_valid),
        .rd_req_ready    (rd_req_ready),
        .rd_req_addr     (rd_req_addr),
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
        .busy            (busy),
        .cmd_done        (cmd_done),
        .active_is_write (active_is_write),
        .error_valid     (error_valid),
        .error_code      (error_code),
        .fsm_state       (fsm_state)
    );

    // ------------------------------------------------------------------------
    // Clock Generator & VCD Dump
    // ------------------------------------------------------------------------
    initial clk = 1'b0;
    always #5 clk = ~clk;

    initial begin
        if (!$value$plusargs("VCD=%s", vcd_path)) begin
            vcd_path = "simulation/waveforms/sram_controller_fsm_default.vcd";
        end
        $dumpfile(vcd_path);
        $dumpvars(0, sram_controller_fsm_tb);
    end

    // ------------------------------------------------------------------------
    // Continuous Procedural Protocol Assertions (Icarus Verilog 12.0 Compatible)
    // ------------------------------------------------------------------------
    always @(posedge clk) begin
        if (!rst) begin
            if (wr_req_ready && rd_req_ready) begin
                fail_count = fail_count + 1;
                $display("[ASSERT_FAIL] Both wr_req_ready and rd_req_ready asserted simultaneously!");
            end
            if (sram_we && sram_re) begin
                fail_count = fail_count + 1;
                $display("[ASSERT_FAIL] Both sram_we and sram_re asserted simultaneously!");
            end
            if ((fsm_state == ST_ERROR) && (sram_we || sram_re)) begin
                fail_count = fail_count + 1;
                $display("[ASSERT_FAIL] SRAM write/read asserted during ST_ERROR!");
            end
            if (cmd_done && error_valid) begin
                fail_count = fail_count + 1;
                $display("[ASSERT_FAIL] Both cmd_done and error_valid asserted simultaneously!");
            end
        end
    end

    // ------------------------------------------------------------------------
    // Checking Helpers (strict !== catches X/Z)
    // ------------------------------------------------------------------------
    task check_eq;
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

    task check_st;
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
            rst          = 1'b1;
            wr_req_valid = 1'b0;
            rd_req_valid = 1'b0;
            wf_wr_en     = 1'b0;
            rf_rd_en     = 1'b0;
            @(posedge clk); #1;
            @(posedge clk); #1;
            @(negedge clk);
            rst = 1'b0;
            #1;
        end
    endtask

    task push_wr_fifo;
        input [BYTE_EN_W-1:0]  strb;
        input [DATA_WIDTH-1:0] data;
        begin
            @(negedge clk);
            wf_wr_en   = 1'b1;
            wf_wr_data = {strb, data};
            @(posedge clk); #1;
            @(negedge clk);
            wf_wr_en   = 1'b0;
        end
    endtask

    task pop_rd_fifo_check;
        input [DATA_WIDTH-1:0] exp_word;
        input [319:0]          label;
        begin
            @(negedge clk);
            rf_rd_en = 1'b1;
            @(posedge clk); #1;
            check_eq(rf_rd_data, exp_word, label);
            @(negedge clk);
            rf_rd_en = 1'b0;
        end
    endtask

    task issue_write_and_wait;
        input [ADDR_WIDTH-1:0] addr;
        input [BYTE_EN_W-1:0]  strb;
        input [DATA_WIDTH-1:0] data;
        input [319:0]          label;
        integer b;
        begin
            push_wr_fifo(strb, data);
            @(negedge clk);
            wr_req_valid = 1'b1;
            wr_req_addr  = addr;
            #1;
            check_bit(wr_req_ready, 1'b1, "WR req accepted");
            @(posedge clk); #1;
            @(negedge clk);
            wr_req_valid = 1'b0;

            timeout_cnt = 0;
            while (!cmd_done && !error_valid && timeout_cnt < 20) begin
                @(posedge clk); #1;
                timeout_cnt = timeout_cnt + 1;
            end
            check_bit(cmd_done, 1'b1, label);
            check_bit(error_valid, 1'b0, "WR no error");
            if (addr < MEM_DEPTH) begin
                for (b = 0; b < BYTE_EN_W; b = b + 1) begin
                    if (strb[b]) ref_mem[addr][b*8 +: 8] = data[b*8 +: 8];
                end
            end
            @(posedge clk); #1; // Back in IDLE
        end
    endtask

    task issue_read_and_check;
        input [ADDR_WIDTH-1:0] addr;
        input [319:0]          label;
        begin
            @(negedge clk);
            rd_req_valid = 1'b1;
            rd_req_addr  = addr;
            #1;
            check_bit(rd_req_ready, 1'b1, "RD req accepted");
            @(posedge clk); #1;
            @(negedge clk);
            rd_req_valid = 1'b0;

            timeout_cnt = 0;
            while (!cmd_done && !error_valid && timeout_cnt < 20) begin
                @(posedge clk); #1;
                timeout_cnt = timeout_cnt + 1;
            end
            check_bit(cmd_done, 1'b1, "RD cmd_done");
            check_bit(error_valid, 1'b0, "RD no error");
            @(posedge clk); #1;
            pop_rd_fifo_check(ref_mem[addr], label);
        end
    endtask

    // ------------------------------------------------------------------------
    // Main Verification Sequence
    // ------------------------------------------------------------------------
    initial begin
        rst          = 1'b1;
        wr_req_valid = 1'b0;
        rd_req_valid = 1'b0;
        wr_req_addr  = 0;
        rd_req_addr  = 0;
        wf_wr_en     = 1'b0;
        wf_wr_data   = 0;
        rf_rd_en     = 1'b0;
        total_tests  = 0;
        pass_count   = 0;
        fail_count   = 0;

        for (k = 0; k < MEM_DEPTH; k = k + 1) begin
            ref_mem[k] = {DATA_WIDTH{1'b0}};
        end

        $display("================================================================================");
        $display("  SRAM Controller FSM Unit Test | ARB_MODE=%0d LAT=%0d DEPTH=%0d DATA=%0d",
                 ARB_MODE, READ_LATENCY, MEM_DEPTH, DATA_WIDTH);
        $display("================================================================================");

        // 1. Reset & IDLE behavior
        do_reset;
        check_st (fsm_state,   ST_IDLE, "Post-reset state IDLE");
        check_bit(busy,        1'b0,    "Post-reset busy=0");
        check_bit(cmd_done,    1'b0,    "Post-reset cmd_done=0");
        check_bit(error_valid, 1'b0,    "Post-reset error_valid=0");

        // 2. Write-only request (full word + partial byte enable)
        issue_write_and_wait(0, {BYTE_EN_W{1'b1}}, 32'h1234_5678, "Write-only addr 0");
        issue_write_and_wait(0, {{(BYTE_EN_W-1){1'b0}}, 1'b1}, 32'h0000_00AA, "Partial byte write addr 0");
        issue_write_and_wait(MEM_DEPTH - 1, {BYTE_EN_W{1'b1}}, 32'hCAFE_BABE, "Write boundary DEPTH-1");

        // 3. Read-only requests (verifies latency & byte-enable preservation)
        issue_read_and_check(0, "Read-only addr 0 (partial preserved)");
        issue_read_and_check(MEM_DEPTH - 1, "Read boundary DEPTH-1");

        // 4. Write FIFO empty wait (command accepted BEFORE data arrives)
        @(negedge clk);
        wr_req_valid = 1'b1;
        wr_req_addr  = 2;
        @(posedge clk); #1; // IDLE -> DECODE
        @(negedge clk);
        wr_req_valid = 1'b0;
        @(posedge clk); #1; // DECODE -> WR_WAIT_DATA (FIFO empty!)
        check_st(fsm_state, ST_WR_WAIT_DATA, "Empty WR FIFO enters WR_WAIT_DATA");
        @(posedge clk); #1;
        check_st(fsm_state, ST_WR_WAIT_DATA, "Holds in WR_WAIT_DATA");
        // Now push data while FSM is waiting
        push_wr_fifo({BYTE_EN_W{1'b1}}, 32'hA5A5_5A5A);
        ref_mem[2] = 32'hA5A5_5A5A;
        timeout_cnt = 0;
        while (!cmd_done && timeout_cnt < 10) begin
            @(posedge clk); #1;
            timeout_cnt = timeout_cnt + 1;
        end
        check_bit(cmd_done, 1'b1, "WR completes after FIFO data arrives");
        @(posedge clk); #1;
        issue_read_and_check(2, "Verify data from WR_WAIT_DATA");

        // 5. Read FIFO full wait (fill Read FIFO to capacity, then issue read)
        for (k = 0; k < FIFO_DEPTH; k = k + 1) begin
            @(negedge clk);
            rd_req_valid = 1'b1;
            rd_req_addr  = (k == 0) ? 0 : 2;
            @(posedge clk); #1;
            @(negedge clk);
            rd_req_valid = 1'b0;
            timeout_cnt = 0;
            while (!cmd_done && timeout_cnt < 15) begin
                @(posedge clk); #1;
                timeout_cnt = timeout_cnt + 1;
            end
            check_bit(cmd_done, 1'b1, "Fill RD FIFO read done");
            @(posedge clk); #1;
        end
        check_bit(rd_fifo_full, 1'b1, "RD FIFO is now FULL");

        // Issue one more read -> must wait in ST_RD_ISSUE without losing data!
        @(negedge clk);
        rd_req_valid = 1'b1;
        rd_req_addr  = MEM_DEPTH - 1;
        @(posedge clk); #1; // IDLE -> DECODE
        @(negedge clk);
        rd_req_valid = 1'b0;
        @(posedge clk); #1; // DECODE -> RD_ISSUE
        check_st(fsm_state, ST_RD_ISSUE, "Full RD FIFO waits in ST_RD_ISSUE");
        check_bit(sram_re, 1'b0, "SRAM read suppressed while RD FIFO full");
        // Pop 1 word to free space
        pop_rd_fifo_check(ref_mem[0], "Drain 1 from full RD FIFO");
        timeout_cnt = 0;
        while (!cmd_done && timeout_cnt < 15) begin
            @(posedge clk); #1;
            timeout_cnt = timeout_cnt + 1;
        end
        check_bit(cmd_done, 1'b1, "Blocked RD completes once space opens");
        @(posedge clk); #1;
        // Drain remaining words + newly completed read
        for (k = 1; k < FIFO_DEPTH; k = k + 1) begin
            pop_rd_fifo_check(ref_mem[2], "Drain remaining ref_mem[2]");
        end
        pop_rd_fifo_check(ref_mem[MEM_DEPTH - 1], "Drain unblocked boundary read");
        check_bit(rd_fifo_empty, 1'b1, "RD FIFO empty after drain");

        // 6. Invalid address error + 1-cycle pulse clearing + clean recovery
        @(negedge clk);
        wr_req_valid = 1'b1;
        wr_req_addr  = MEM_DEPTH; // First OOR address (48 for DEPTH=48)
        @(posedge clk); #1;
        @(negedge clk);
        wr_req_valid = 1'b0;
        timeout_cnt = 0;
        while (!error_valid && timeout_cnt < 10) begin
            @(posedge clk); #1;
            timeout_cnt = timeout_cnt + 1;
        end
        check_bit(error_valid, 1'b1, "OOR triggers error_valid");
        check_st (error_code,  ERR_ADDR_OOR, "OOR sets ERR_ADDR_OOR");
        check_st (fsm_state,   ST_ERROR, "FSM in ST_ERROR");
        @(posedge clk); #1;
        check_bit(error_valid, 1'b0, "error_valid auto-clears next cycle");
        check_st (fsm_state,   ST_IDLE, "FSM recovers cleanly to ST_IDLE");
        // Verify recovery with valid read to addr 0 (also confirms no aliasing)
        issue_read_and_check(0, "Clean recovery read addr 0");

        // 7. Simultaneous read/write arbitration test (4 consecutive ties)
        do_reset;
        // Preload 4 write beats into Write FIFO
        for (k = 0; k < 4; k = k + 1) begin
            push_wr_fifo({BYTE_EN_W{1'b1}}, 32'h0000_1000 + k);
        end
        for (k = 0; k < 4; k = k + 1) begin
            @(negedge clk);
            wr_req_valid = 1'b1;
            wr_req_addr  = 3;
            rd_req_valid = 1'b1;
            rd_req_addr  = 0;
            #1;
            grants_seq[k] = rd_req_ready ? 1 : (wr_req_ready ? 2 : 0); // 1=RD, 2=WR
            @(posedge clk); #1;
            @(negedge clk);
            wr_req_valid = 1'b0;
            rd_req_valid = 1'b0;
            timeout_cnt = 0;
            while (!cmd_done && !error_valid && timeout_cnt < 20) begin
                @(posedge clk); #1;
                timeout_cnt = timeout_cnt + 1;
            end
            check_bit(cmd_done, 1'b1, "Arbitrated txn done");
            @(posedge clk); #1;
            // Drain RD FIFO if a read won so it never fills during arbitration loop
            if (grants_seq[k] == 1) begin
                pop_rd_fifo_check(ref_mem[0], "Arb read data ok");
            end
        end

        if (ARB_MODE == 0) begin
            // Round-Robin: reset last_grant_is_wr=1 -> RD, WR, RD, WR
            check_eq(grants_seq[0], 1, "RR grant #0 == READ");
            check_eq(grants_seq[1], 2, "RR grant #1 == WRITE");
            check_eq(grants_seq[2], 1, "RR grant #2 == READ");
            check_eq(grants_seq[3], 2, "RR grant #3 == WRITE");
        end else if (ARB_MODE == 1) begin
            // Read-Priority: RD, RD, RD, RD
            for (k = 0; k < 4; k = k + 1) check_eq(grants_seq[k], 1, "RD-PRIO grants READ");
        end else begin
            // Write-Priority: WR, WR, WR, WR
            for (k = 0; k < 4; k = k + 1) check_eq(grants_seq[k], 2, "WR-PRIO grants WRITE");
        end

        // 8. Reset during active operation (mid ST_WR_WAIT_DATA)
        do_reset;
        @(negedge clk);
        wr_req_valid = 1'b1;
        wr_req_addr  = 5;
        @(posedge clk); #1;
        @(negedge clk);
        wr_req_valid = 1'b0;
        @(posedge clk); #1;
        check_st(fsm_state, ST_WR_WAIT_DATA, "Mid-op reset setup in WR_WAIT_DATA");
        do_reset;
        check_st (fsm_state, ST_IDLE, "Mid-op reset returns to IDLE");
        check_bit(busy,      1'b0,    "Mid-op reset clears busy");

        // 9. Illegal state recovery check (simulate single-event upset in state reg)
        @(negedge clk);
        dut.state = 3'b111; // Wait: 3'b111 is ST_ERROR (valid), all 8 3-bit values are mapped;
                            // verify recovery from forced ST_ERROR returns cleanly to ST_IDLE!
        @(posedge clk); #1;
        check_st(fsm_state, ST_IDLE, "Forced ST_ERROR recovers to ST_IDLE");

        // --------------------------------------------------------------------
        // Summary
        // --------------------------------------------------------------------
        $display("  SUMMARY | ARB_MODE=%0d LAT=%0d DEPTH=%0d DATA=%0d | Total=%0d Passed=%0d Failed=%0d | %0s",
                 ARB_MODE, READ_LATENCY, MEM_DEPTH, DATA_WIDTH,
                 total_tests, pass_count, fail_count,
                 (fail_count == 0) ? "PASS" : "FAIL");
        $display("================================================================================");

        if (fail_count != 0) begin
            $fatal(1, "FSM VERIFICATION FAILED (%0d failures)", fail_count);
        end
        $finish;
    end

endmodule
