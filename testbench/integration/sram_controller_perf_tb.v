// ============================================================================
// Testbench:   sram_controller_perf_tb
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 8 — Performance Analysis Benchmark
// Description: Measures actual simulated cycle counts, cycles/beat, effective
//              beats/cycle, bytes/cycle, idle cycles, and backpressure stall
//              cycles on the ACTUAL sram_controller_top + external sram_model
//              while verifying read-data integrity on every beat.
//
// Measurement Boundary (Consistent Across All Scenarios):
//   - t_start: rising clock edge where cmd_valid && cmd_ready handshakes.
//   - t_end (write): rising clock edge where burst_done == 1.
//   - t_end (read):  later of (final rd_data_valid && rd_data_ready edge)
//                    and (burst_done == 1 edge), capturing full host drain.
// ============================================================================

`timescale 1ns/1ps

module sram_controller_perf_tb;

    parameter integer DATA_WIDTH    = 32;
    parameter integer ADDR_WIDTH    = 8;
    parameter integer MEM_DEPTH     = 256;
    parameter integer READ_LATENCY  = 1;
    parameter integer FIFO_DEPTH    = 8;
    parameter integer MAX_BURST_LEN = 16;
    parameter integer BURST_LEN_W   = 4;
    parameter integer ARB_MODE      = 0;

    localparam integer BYTE_EN_W = DATA_WIDTH / 8;
    localparam integer AF_THRESH = FIFO_DEPTH - 2;
    localparam integer AE_THRESH = (FIFO_DEPTH >= 4) ? 2 : 1;

    reg                    clk, rst;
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
    wire                   sram_rvalid, sram_addr_err;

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
        .clk(clk), .rst(rst),
        .cmd_valid(cmd_valid), .cmd_ready(cmd_ready), .cmd_is_write(cmd_is_write),
        .cmd_addr(cmd_addr), .cmd_len(cmd_len),
        .wr_data_valid(wr_data_valid), .wr_data_ready(wr_data_ready),
        .wr_data(wr_data), .wr_strb(wr_strb),
        .rd_data_valid(rd_data_valid), .rd_data_ready(rd_data_ready), .rd_data(rd_data),
        .busy(busy), .burst_done(burst_done), .burst_error(burst_error),
        .error_code(error_code), .curr_addr(curr_addr),
        .beats_remaining(beats_remaining), .beats_completed(beats_completed),
        .last_beat(last_beat), .fsm_state(fsm_state), .burst_state(burst_state),
        .wr_fifo_full(wr_fifo_full), .wr_fifo_empty(wr_fifo_empty),
        .wr_fifo_almost_full(wr_fifo_af), .wr_fifo_almost_empty(wr_fifo_ae),
        .wr_fifo_overflow(wr_fifo_ovf), .wr_fifo_underflow(wr_fifo_unf),
        .rd_fifo_full(rd_fifo_full), .rd_fifo_empty(rd_fifo_empty),
        .rd_fifo_almost_full(rd_fifo_af), .rd_fifo_almost_empty(rd_fifo_ae),
        .rd_fifo_overflow(rd_fifo_ovf), .rd_fifo_underflow(rd_fifo_unf),
        .sram_cs(sram_cs), .sram_we(sram_we), .sram_re(sram_re),
        .sram_addr(sram_addr), .sram_wdata(sram_wdata), .sram_be(sram_be),
        .sram_rdata(sram_rdata), .sram_rvalid(sram_rvalid), .sram_addr_err(sram_addr_err)
    );

    sram_model #(
        .DATA_WIDTH(DATA_WIDTH), .ADDR_WIDTH(ADDR_WIDTH),
        .MEM_DEPTH(MEM_DEPTH), .READ_LATENCY(READ_LATENCY),
        .INIT_FILE(""), .INIT_ZERO(1)
    ) u_sram (
        .clk(clk), .rst(rst), .cs(sram_cs), .we(sram_we), .re(sram_re),
        .addr(sram_addr), .wdata(sram_wdata), .be(sram_be),
        .rdata(sram_rdata), .rvalid(sram_rvalid), .addr_err(sram_addr_err)
    );

    initial clk = 1'b0;
    always #5 clk = ~clk;

    reg [1023:0] vcd_path;
    initial begin
        if (!$value$plusargs("VCD=%s", vcd_path)) begin
            vcd_path = "simulation/waveforms/sram_controller_perf_default.vcd";
        end
        $dumpfile(vcd_path);
        $dumpvars(0, sram_controller_perf_tb);
    end

    integer cyc;
    integer total_checks, pass_count, fail_count;
    integer idle_cnt, bp_stall_cnt;
    reg     measuring;
    reg     meas_is_wr;

    reg [DATA_WIDTH-1:0] ref_mem [0:MEM_DEPTH-1];

    always @(posedge clk) begin
        cyc = cyc + 1;
        if (!rst && measuring) begin
            if (!sram_we && !sram_re && !rd_data_valid) idle_cnt = idle_cnt + 1;
            if (!meas_is_wr && (rd_data_valid && !rd_data_ready)) bp_stall_cnt = bp_stall_cnt + 1;
            if ( meas_is_wr && (fsm_state == 3'b010) && wr_fifo_empty) bp_stall_cnt = bp_stall_cnt + 1;
        end
    end

    function [DATA_WIDTH-1:0] mk_word;
        input integer tag;
        integer fb;
        begin
            mk_word = {DATA_WIDTH{1'b0}};
            for (fb = 0; fb < BYTE_EN_W; fb = fb + 1) begin
                mk_word[fb*8 +: 8] = (tag[7:0] ^ (fb[7:0] * 8'h31)) + fb[7:0];
            end
        end
    endfunction

    task do_reset;
        begin
            measuring     = 1'b0;
            @(negedge clk);
            rst           = 1'b1;
            cmd_valid     = 1'b0;
            wr_data_valid = 1'b0;
            rd_data_ready = 1'b0;
            repeat (2) @(posedge clk); #1;
            @(negedge clk);
            rst = 1'b0;
            #1;
        end
    endtask

    task report_metric;
        input [127:0] name;
        input integer beats;
        input integer total_cyc;
        input integer idle_c;
        input integer stall_c;
        real cpb, bpc, bypc;
        begin
            cpb  = (1.0 * total_cyc) / beats;
            bpc  = (1.0 * beats) / total_cyc;
            bypc = (1.0 * beats * BYTE_EN_W) / total_cyc;
            $display("METRIC | name=%0s beats=%0d cycles=%0d cyc_per_beat=%0.2f beats_per_cyc=%0.3f bytes_per_cyc=%0.2f idle=%0d stall=%0d",
                     name, beats, total_cyc, cpb, bpc, bypc, idle_c, stall_c);
        end
    endtask

    task bench_write;
        input [127:0] name;
        input integer base_addr;
        input integer beats;
        input integer seed_tag;
        input integer wr_gap_cyc; // 0 = continuous, >0 = inter-beat idle gap
        integer t_start, t_end, sent, gap_left, wait_cnt;
        begin
            sent         = 0;
            gap_left     = 0;
            wait_cnt     = 0;
            idle_cnt     = 0;
            bp_stall_cnt = 0;
            meas_is_wr   = 1'b1;
            measuring    = 1'b0;

            @(negedge clk);
            cmd_valid     = 1'b1;
            cmd_is_write  = 1'b1;
            cmd_addr      = base_addr[ADDR_WIDTH-1:0];
            cmd_len       = (beats - 1);
            wr_data_valid = 1'b1;
            wr_data       = mk_word(seed_tag);
            wr_strb       = {BYTE_EN_W{1'b1}};
            @(posedge clk);
            t_start   = cyc;
            measuring = 1'b1;
            if (wr_data_ready) begin
                ref_mem[base_addr] = mk_word(seed_tag);
                sent               = 1;
                gap_left           = wr_gap_cyc;
            end
            #1;
            @(negedge clk);
            cmd_valid     = 1'b0;
            wr_data_valid = 1'b0;

            while (!burst_done && !burst_error && wait_cnt < 500) begin
                if (sent < beats) begin
                    if (gap_left > 0) begin
                        gap_left      = gap_left - 1;
                        wr_data_valid = 1'b0;
                    end else begin
                        wr_data_valid = 1'b1;
                        wr_data       = mk_word(seed_tag + sent);
                        wr_strb       = {BYTE_EN_W{1'b1}};
                    end
                    @(posedge clk); #1;
                    if (wr_data_valid && wr_data_ready) begin
                        ref_mem[base_addr + sent] = mk_word(seed_tag + sent);
                        sent                      = sent + 1;
                        gap_left                  = wr_gap_cyc;
                    end
                    @(negedge clk);
                    wr_data_valid = 1'b0;
                end else begin
                    @(posedge clk); #1;
                    @(negedge clk);
                end
                wait_cnt = wait_cnt + 1;
            end

            t_end     = cyc;
            measuring = 1'b0;

            total_checks = total_checks + 1;
            if (burst_done && !burst_error && (sent == beats)) pass_count = pass_count + 1;
            else begin
                fail_count = fail_count + 1;
                $display("[FAIL] %0s done=%b err=%b sent=%0d/%0d", name, burst_done, burst_error, sent, beats);
            end

            report_metric(name, beats, (t_end - t_start), idle_cnt, bp_stall_cnt);
            @(posedge clk); #1;
        end
    endtask

    task bench_read;
        input [127:0] name;
        input integer base_addr;
        input integer beats;
        input integer bp_period; // 0 = always ready, 4 = ready 1 of 4 cycles
        integer t_start, t_end, recvd, wait_cnt;
        begin
            recvd        = 0;
            wait_cnt     = 0;
            idle_cnt     = 0;
            bp_stall_cnt = 0;
            meas_is_wr   = 1'b0;
            measuring    = 1'b0;

            @(negedge clk);
            cmd_valid     = 1'b1;
            cmd_is_write  = 1'b0;
            cmd_addr      = base_addr[ADDR_WIDTH-1:0];
            cmd_len       = (beats - 1);
            rd_data_ready = 1'b0;
            @(posedge clk);
            t_start   = cyc;
            measuring = 1'b1;
            #1;
            @(negedge clk);
            cmd_valid     = 1'b0;

            while (((recvd < beats) || busy) && !burst_error && wait_cnt < 600) begin
                rd_data_ready = (bp_period == 0) ? 1'b1 : ((wait_cnt % bp_period) == 0);
                @(posedge clk);
                if (rd_data_valid && rd_data_ready) begin
                    total_checks = total_checks + 1;
                    if (rd_data === ref_mem[base_addr + recvd]) pass_count = pass_count + 1;
                    else begin
                        fail_count = fail_count + 1;
                        $display("[FAIL] %0s beat=%0d act=0x%0h exp=0x%0h", name, recvd, rd_data, ref_mem[base_addr + recvd]);
                    end
                    recvd = recvd + 1;
                end
                #1;
                @(negedge clk);
                wait_cnt = wait_cnt + 1;
            end

            t_end         = cyc;
            measuring     = 1'b0;
            rd_data_ready = 1'b0;

            total_checks = total_checks + 1;
            if (!burst_error && (recvd == beats)) pass_count = pass_count + 1;
            else begin
                fail_count = fail_count + 1;
                $display("[FAIL] %0s err=%b recvd=%0d/%0d", name, burst_error, recvd, beats);
            end

            report_metric(name, beats, (t_end - t_start), idle_cnt, bp_stall_cnt);
            @(posedge clk); #1;
        end
    endtask

    integer i;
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
        cyc           = 0;
        measuring     = 1'b0;
        meas_is_wr    = 1'b0;
        idle_cnt      = 0;
        bp_stall_cnt  = 0;
        total_checks  = 0;
        pass_count    = 0;
        fail_count    = 0;

        for (i = 0; i < MEM_DEPTH; i = i + 1) ref_mem[i] = {DATA_WIDTH{1'b0}};

        $display("================================================================================");
        $display("  STAGE 8 PERF | DATA=%0d DEPTH=%0d LAT=%0d FIFO=%0d ARB=%0d",
                 DATA_WIDTH, MEM_DEPTH, READ_LATENCY, FIFO_DEPTH, ARB_MODE);
        $display("================================================================================");

        do_reset;

        bench_write("WR_1",     0, 1,  10, 0);
        bench_read ("RD_1",     0, 1,  0);
        bench_write("WR_4",     0, 4,  20, 0);
        bench_write("WR_8",     0, 8,  30, 0);
        bench_write("WR_16",    0, 16, 40, 0);
        bench_read ("RD_4",     0, 4,  0);
        bench_read ("RD_8",     0, 8,  0);
        bench_read ("RD_16",    0, 16, 0);
        bench_read ("RD_16_BP", 0, 16, 4);
        bench_write("WR_16_BP", 0, 16, 80, 5); // 5-cycle inter-beat write delay forces ST_WR_WAIT_DATA

        $display("  SUMMARY | Total=%0d Passed=%0d Failed=%0d | %0s",
                 total_checks, pass_count, fail_count, (fail_count == 0) ? "PASS" : "FAIL");
        $display("================================================================================");

        if (fail_count != 0) $fatal(1, "PERF BENCH FAILED (%0d failures)", fail_count);
        $finish;
    end

endmodule
