// ============================================================================
// Module:      sync_fifo
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 3 — Advanced Parameterized Synchronous FIFO Architecture
// Description: Reusable, synthesizable, parameterized synchronous FIFO for
//              both write-data buffering ({wr_strb, wr_data}) and read-data
//              buffering (sram_rdata) inside the SRAM controller.
//
// Read-Data Timing:
//              SYNCHRONOUS registered read output (rd_data).
//              When rd_en && !empty is sampled on rising edge N, mem[rd_ptr]
//              is loaded into rd_data and appears after edge N (1-cycle read
//              latency). When no read is accepted, rd_data holds its previous
//              value.
//
// Simultaneous Read/Write Policy (Exact Deterministic Behavior):
//              - Partially full (!full && !empty): BOTH write and read execute;
//                occupancy remains unchanged; overflow=0, underflow=0.
//              - Empty (empty == 1): WRITE executes (occupancy 0 -> 1); READ is
//                REJECTED (no bypass/underflow), rd_ptr unchanged, underflow=1.
//              - Full (full == 1): READ executes (occupancy DEPTH -> DEPTH-1);
//                WRITE is REJECTED (no overwrite), wr_ptr unchanged, overflow=1.
//
// Integration Note (SRAM Read/Write FIFOs):
//              - Write FIFO packs {wr_strb, wr_data} with width = DATA_WIDTH +
//                (DATA_WIDTH/8). Controller checks !empty before popping.
//              - Read FIFO stores sram_rdata (width = DATA_WIDTH). Because
//                sram_model returns data with READ_LATENCY cycles via rvalid,
//                the controller MUST reserve space before issuing SRAM reads
//                (e.g., single-in-flight with !full, or occupancy + in_flight
//                < FIFO_DEPTH) so valid SRAM responses are never dropped.
//
// Reset Behavior:
//              Active-high synchronous reset (rst) clears pointers, occupancy,
//              rd_data, overflow, and underflow. The storage array mem[] is
//              intentionally NOT reset (standard synthesis/BRAM practice).
//
// Standards:   Synthesizable Verilog-2001 (compatible with Icarus Verilog
//              -g2005 / -g2012, Yosys, Vivado, Quartus).
// ============================================================================

`timescale 1ns/1ps

module sync_fifo #(
    parameter integer DATA_WIDTH             = 32,
    parameter integer FIFO_DEPTH             = 16,
    parameter integer ALMOST_FULL_THRESHOLD  = FIFO_DEPTH - 2,
    parameter integer ALMOST_EMPTY_THRESHOLD = 2
) (
    input  wire                  clk,          // System clock (posedge triggered)
    input  wire                  rst,          // Active-high synchronous reset
    input  wire                  wr_en,        // Write request enable
    input  wire [DATA_WIDTH-1:0] wr_data,      // Write data input
    input  wire                  rd_en,        // Read request enable
    output reg  [DATA_WIDTH-1:0] rd_data,      // Registered synchronous read data
    output wire                  full,         // 1 when occupancy == FIFO_DEPTH
    output wire                  empty,        // 1 when occupancy == 0
    output wire                  almost_full,  // 1 when occupancy >= ALMOST_FULL_THRESHOLD
    output wire                  almost_empty, // 1 when occupancy <= ALMOST_EMPTY_THRESHOLD
    output reg                   overflow,     // 1-cycle pulse on rejected write when full
    output reg                   underflow,    // 1-cycle pulse on rejected read when empty
    output reg  [PTR_WIDTH:0]    occupancy     // Current word count [0..FIFO_DEPTH]
);

    // ------------------------------------------------------------------------
    // Verilog-2001 Ceiling Log2 Helper for Pointer Sizing
    // ------------------------------------------------------------------------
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

    localparam integer           PTR_WIDTH      = (FIFO_DEPTH <= 2) ? 1 : clog2(FIFO_DEPTH);
    localparam [PTR_WIDTH:0]     FIFO_DEPTH_U   = FIFO_DEPTH;
    localparam [PTR_WIDTH:0]     ALMOST_FULL_U  = ALMOST_FULL_THRESHOLD;
    localparam [PTR_WIDTH:0]     ALMOST_EMPTY_U = ALMOST_EMPTY_THRESHOLD;
    localparam [PTR_WIDTH:0]     ZERO_OCC       = {(PTR_WIDTH+1){1'b0}};
    localparam [PTR_WIDTH:0]     ONE_OCC        = {{PTR_WIDTH{1'b0}}, 1'b1};

    // ------------------------------------------------------------------------
    // Storage Array & Pointers (mem[] intentionally NOT reset on rst)
    // Power-of-two FIFO_DEPTH gives exact wrap-around on PTR_WIDTH-bit pointers.
    // ------------------------------------------------------------------------
    reg [DATA_WIDTH-1:0] mem [0:FIFO_DEPTH-1];
    reg [PTR_WIDTH-1:0]  wr_ptr;
    reg [PTR_WIDTH-1:0]  rd_ptr;

    // ------------------------------------------------------------------------
    // Status Flags (Combinational from Occupancy Counter)
    // ------------------------------------------------------------------------
    assign full         = (occupancy == FIFO_DEPTH_U);
    assign empty        = (occupancy == ZERO_OCC);
    assign almost_full  = (occupancy >= ALMOST_FULL_U);
    assign almost_empty = (occupancy <= ALMOST_EMPTY_U);

    // ------------------------------------------------------------------------
    // Qualified Write / Read & Error Events
    // ------------------------------------------------------------------------
    wire wr_accept;
    wire rd_accept;
    wire overflow_evt;
    wire underflow_evt;

    assign wr_accept     = wr_en && !full;
    assign rd_accept     = rd_en && !empty;
    assign overflow_evt  = wr_en && full;
    assign underflow_evt = rd_en && empty;

    // ------------------------------------------------------------------------
    // Synchronous Write, Read, Pointer, Occupancy, and Error Logic
    // ------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            wr_ptr    <= {PTR_WIDTH{1'b0}};
            rd_ptr    <= {PTR_WIDTH{1'b0}};
            occupancy <= ZERO_OCC;
            rd_data   <= {DATA_WIDTH{1'b0}};
            overflow  <= 1'b0;
            underflow <= 1'b0;
        end else begin
            // Write port (blocked when full)
            if (wr_accept) begin
                mem[wr_ptr] <= wr_data;
                wr_ptr      <= wr_ptr + {{(PTR_WIDTH-1){1'b0}}, 1'b1};
            end

            // Synchronous read port (blocked when empty; holds rd_data otherwise)
            if (rd_accept) begin
                rd_data <= mem[rd_ptr];
                rd_ptr  <= rd_ptr + {{(PTR_WIDTH-1){1'b0}}, 1'b1};
            end

            // Exact occupancy tracking (handles simultaneous R/W cleanly)
            case ({wr_accept, rd_accept})
                2'b10:   occupancy <= occupancy + ONE_OCC;
                2'b01:   occupancy <= occupancy - ONE_OCC;
                default: occupancy <= occupancy;
            endcase

            // Registered 1-cycle overflow / underflow error pulses
            overflow  <= overflow_evt;
            underflow <= underflow_evt;
        end
    end

    // ------------------------------------------------------------------------
    // Simulation-Only Parameter Validation
    // ------------------------------------------------------------------------
`ifndef SYNTHESIS
    initial begin
        if (DATA_WIDTH < 1) begin
            $display("[FIFO_PARAM_ERR] DATA_WIDTH (%0d) must be >= 1.", DATA_WIDTH);
            $finish(1);
        end
        if ((FIFO_DEPTH < 2) || ((FIFO_DEPTH & (FIFO_DEPTH - 1)) != 0)) begin
            $display("[FIFO_PARAM_ERR] FIFO_DEPTH (%0d) must be a power of 2 >= 2.", FIFO_DEPTH);
            $finish(1);
        end
        if ((ALMOST_FULL_THRESHOLD < 1) || (ALMOST_FULL_THRESHOLD >= FIFO_DEPTH)) begin
            $display("[FIFO_PARAM_ERR] ALMOST_FULL_THRESHOLD (%0d) must be in [1, %0d].",
                     ALMOST_FULL_THRESHOLD, FIFO_DEPTH - 1);
            $finish(1);
        end
        if ((ALMOST_EMPTY_THRESHOLD < 1) || (ALMOST_EMPTY_THRESHOLD >= FIFO_DEPTH)) begin
            $display("[FIFO_PARAM_ERR] ALMOST_EMPTY_THRESHOLD (%0d) must be in [1, %0d].",
                     ALMOST_EMPTY_THRESHOLD, FIFO_DEPTH - 1);
            $finish(1);
        end
        if (ALMOST_EMPTY_THRESHOLD > ALMOST_FULL_THRESHOLD) begin
            $display("[FIFO_PARAM_ERR] ALMOST_EMPTY_THRESHOLD (%0d) must be <= ALMOST_FULL_THRESHOLD (%0d).",
                     ALMOST_EMPTY_THRESHOLD, ALMOST_FULL_THRESHOLD);
            $finish(1);
        end
    end
`endif

endmodule
