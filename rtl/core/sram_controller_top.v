// ============================================================================
// Module:      sram_controller_top
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 6 — Complete RTL Integration
// Description: Synthesizable top-level parameterized SRAM controller wrapper
//              integrating all four previously approved controller submodules:
//                - u_burst   : burst_engine        (Stage 5)
//                - u_fsm     : sram_controller_fsm (Stage 4)
//                - u_wr_fifo : sync_fifo           (Stage 3, {strb, wdata})
//                - u_rd_fifo : sync_fifo           (Stage 3, rdata)
//              The external SRAM memory model (Stage 2 sram_model) is kept
//              strictly OUTSIDE this synthesizable module so the controller
//              remains directly reusable with real BRAM / ASIC SRAM macros.
//
// Read-Data Handshake Adapter:
//              Because sync_fifo uses a synchronous 1-cycle registered rd_data
//              output, a 1-bit rd_out_valid_r tracker adapts u_rd_fifo to a
//              standard AXI-Stream-like valid/ready host read channel with
//              zero bubble cycles during continuous draining and lossless
//              hold under rd_data_ready == 0 backpressure.
//
// Error & Aborted-Transaction Recovery:
//              - Command-validation errors (ERR_ADDR_OOR, ERR_BURST_BOUNDARY,
//                ERR_BURST_LEN) are rejected before beat 0; burst_error pulses
//                for 1 cycle and the controller auto-recovers to idle.
//              - If a mid-burst read abort leaves unread data inside u_rd_fifo,
//                sync_fifo has no separate flush port: the host asserts active-
//                high synchronous rst to cleanly clear the controller and both
//                FIFOs while committed SRAM contents remain preserved.
//
// Standards:   Synthesizable Verilog-2001 (compatible with Icarus Verilog
//              -g2005 / -g2012, Yosys, Vivado, Quartus).
// ============================================================================

`timescale 1ns/1ps

module sram_controller_top #(
    parameter integer DATA_WIDTH             = 32,
    parameter integer ADDR_WIDTH             = 8,
    parameter integer MEM_DEPTH              = 256,
    parameter integer READ_LATENCY           = 1,
    parameter integer FIFO_DEPTH             = 16,
    parameter integer ALMOST_FULL_THRESHOLD  = FIFO_DEPTH - 2,
    parameter integer ALMOST_EMPTY_THRESHOLD = 2,
    parameter integer MAX_BURST_LEN          = 16,
    parameter integer BURST_LEN_W            = 4,
    parameter integer ARB_MODE               = 0
) (
    input  wire                      clk,
    input  wire                      rst,

    // Host burst command interface (valid/ready handshake)
    input  wire                      cmd_valid,
    output wire                      cmd_ready,
    input  wire                      cmd_is_write,
    input  wire [ADDR_WIDTH-1:0]     cmd_addr,
    input  wire [BURST_LEN_W-1:0]    cmd_len,

    // Host write-data stream interface (valid/ready handshake)
    input  wire                      wr_data_valid,
    output wire                      wr_data_ready,
    input  wire [DATA_WIDTH-1:0]     wr_data,
    input  wire [(DATA_WIDTH/8)-1:0] wr_strb,

    // Host read-data stream interface (valid/ready handshake)
    output wire                      rd_data_valid,
    input  wire                      rd_data_ready,
    output wire [DATA_WIDTH-1:0]     rd_data,

    // Transaction status and error reporting
    output wire                      busy,
    output wire                      burst_done,
    output wire                      burst_error,
    output wire [2:0]                error_code,
    output wire [ADDR_WIDTH-1:0]     curr_addr,
    output wire [BURST_LEN_W:0]      beats_remaining,
    output wire [BURST_LEN_W:0]      beats_completed,
    output wire                      last_beat,
    output wire [2:0]                fsm_state,
    output wire [2:0]                burst_state,

    // FIFO status flags
    output wire                      wr_fifo_full,
    output wire                      wr_fifo_empty,
    output wire                      wr_fifo_almost_full,
    output wire                      wr_fifo_almost_empty,
    output wire                      wr_fifo_overflow,
    output wire                      wr_fifo_underflow,
    output wire                      rd_fifo_full,
    output wire                      rd_fifo_empty,
    output wire                      rd_fifo_almost_full,
    output wire                      rd_fifo_almost_empty,
    output wire                      rd_fifo_overflow,
    output wire                      rd_fifo_underflow,

    // External SRAM interface (connect to sram_model or real SRAM macro)
    output wire                      sram_cs,
    output wire                      sram_we,
    output wire                      sram_re,
    output wire [ADDR_WIDTH-1:0]     sram_addr,
    output wire [DATA_WIDTH-1:0]     sram_wdata,
    output wire [(DATA_WIDTH/8)-1:0] sram_be,
    input  wire [DATA_WIDTH-1:0]     sram_rdata,
    input  wire                      sram_rvalid,
    input  wire                      sram_addr_err
);

    // ------------------------------------------------------------------------
    // Derived Widths & Constant Log2 Helper
    // ------------------------------------------------------------------------
    localparam integer BYTE_EN_W = DATA_WIDTH / 8;
    localparam integer WF_WIDTH  = DATA_WIDTH + BYTE_EN_W;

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

    localparam integer FIFO_PTR_W = (FIFO_DEPTH <= 2) ? 1 : clog2(FIFO_DEPTH);

    // ------------------------------------------------------------------------
    // Internal Interconnect Signals
    // ------------------------------------------------------------------------
    wire                  wr_fifo_wr_en;
    wire [WF_WIDTH-1:0]   wr_fifo_wr_data;
    wire                  wr_fifo_rd_en;
    wire [WF_WIDTH-1:0]   wr_fifo_rd_data;
    wire [FIFO_PTR_W:0]   wr_fifo_occ;

    wire                  rd_fifo_wr_en;
    wire [DATA_WIDTH-1:0] rd_fifo_wr_data;
    wire                  rd_fifo_rd_en;
    wire [DATA_WIDTH-1:0] rd_fifo_rd_data;
    wire [FIFO_PTR_W:0]   rd_fifo_occ;

    wire                  fsm_wr_req_valid;
    wire                  fsm_wr_req_ready;
    wire [ADDR_WIDTH-1:0] fsm_wr_req_addr;

    wire                  fsm_rd_req_valid;
    wire                  fsm_rd_req_ready;
    wire [ADDR_WIDTH-1:0] fsm_rd_req_addr;

    wire                  fsm_busy;
    wire                  fsm_cmd_done;
    wire                  fsm_active_is_write;
    wire                  fsm_error_valid;
    wire [2:0]            fsm_error_code;

    wire                  burst_busy;

    // ------------------------------------------------------------------------
    // Stage 5: Burst Transaction Engine
    // ------------------------------------------------------------------------
    burst_engine #(
        .DATA_WIDTH    (DATA_WIDTH),
        .ADDR_WIDTH    (ADDR_WIDTH),
        .MEM_DEPTH     (MEM_DEPTH),
        .MAX_BURST_LEN (MAX_BURST_LEN),
        .BURST_LEN_W   (BURST_LEN_W)
    ) u_burst (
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

    // ------------------------------------------------------------------------
    // Stage 3: Write Data FIFO (packs {wr_strb, wr_data})
    // ------------------------------------------------------------------------
    sync_fifo #(
        .DATA_WIDTH             (WF_WIDTH),
        .FIFO_DEPTH             (FIFO_DEPTH),
        .ALMOST_FULL_THRESHOLD  (ALMOST_FULL_THRESHOLD),
        .ALMOST_EMPTY_THRESHOLD (ALMOST_EMPTY_THRESHOLD)
    ) u_wr_fifo (
        .clk          (clk),
        .rst          (rst),
        .wr_en        (wr_fifo_wr_en),
        .wr_data      (wr_fifo_wr_data),
        .rd_en        (wr_fifo_rd_en),
        .rd_data      (wr_fifo_rd_data),
        .full         (wr_fifo_full),
        .empty        (wr_fifo_empty),
        .almost_full  (wr_fifo_almost_full),
        .almost_empty (wr_fifo_almost_empty),
        .overflow     (wr_fifo_overflow),
        .underflow    (wr_fifo_underflow),
        .occupancy    (wr_fifo_occ)
    );

    // ------------------------------------------------------------------------
    // Stage 3: Read Data FIFO (buffers returning SRAM read words)
    // ------------------------------------------------------------------------
    sync_fifo #(
        .DATA_WIDTH             (DATA_WIDTH),
        .FIFO_DEPTH             (FIFO_DEPTH),
        .ALMOST_FULL_THRESHOLD  (ALMOST_FULL_THRESHOLD),
        .ALMOST_EMPTY_THRESHOLD (ALMOST_EMPTY_THRESHOLD)
    ) u_rd_fifo (
        .clk          (clk),
        .rst          (rst),
        .wr_en        (rd_fifo_wr_en),
        .wr_data      (rd_fifo_wr_data),
        .rd_en        (rd_fifo_rd_en),
        .rd_data      (rd_fifo_rd_data),
        .full         (rd_fifo_full),
        .empty        (rd_fifo_empty),
        .almost_full  (rd_fifo_almost_full),
        .almost_empty (rd_fifo_almost_empty),
        .overflow     (rd_fifo_overflow),
        .underflow    (rd_fifo_underflow),
        .occupancy    (rd_fifo_occ)
    );

    // ------------------------------------------------------------------------
    // Stage 4: Single-Beat SRAM Controller FSM & Arbiter
    // ------------------------------------------------------------------------
    sram_controller_fsm #(
        .DATA_WIDTH   (DATA_WIDTH),
        .ADDR_WIDTH   (ADDR_WIDTH),
        .MEM_DEPTH    (MEM_DEPTH),
        .READ_LATENCY (READ_LATENCY),
        .ARB_MODE     (ARB_MODE)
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

    // ------------------------------------------------------------------------
    // Read-Data Valid/Ready Adapter (Handles sync_fifo 1-cycle rd_data latency)
    // Pops next word when output stage is empty OR host consumes current word.
    // Preserves full streaming throughput and holds data safely on backpressure.
    // ------------------------------------------------------------------------
    reg rd_out_valid_r;

    assign rd_fifo_rd_en = !rd_fifo_empty && (!rd_out_valid_r || rd_data_ready);

    always @(posedge clk) begin
        if (rst) begin
            rd_out_valid_r <= 1'b0;
        end else if (rd_fifo_rd_en) begin
            rd_out_valid_r <= 1'b1;
        end else if (rd_data_ready) begin
            rd_out_valid_r <= 1'b0;
        end
    end

    assign rd_data_valid = rd_out_valid_r;
    assign rd_data       = rd_fifo_rd_data;
    assign busy          = burst_busy || fsm_busy;

endmodule
