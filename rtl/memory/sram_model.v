// ============================================================================
// Module:      sram_model
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 2 — Parameterized SRAM Memory Model
// Description: Configurable, synchronous single-port SRAM model supporting
//              parameterized DATA_WIDTH, ADDR_WIDTH, MEM_DEPTH, and
//              READ_LATENCY, active-high byte-enable write strobes,
//              address-range validation, conflict detection, and synchronous
//              reset for control/output registers.
//
// Read-During-Write Behavior:
//              This is a single-port SRAM. Read enable (re) and write enable
//              (we) are mutually exclusive on the same clock edge. If both
//              cs && we && re are asserted simultaneously, the transaction is
//              treated as a protocol conflict: addr_err asserts for 1 cycle,
//              NO write is performed, and NO read is pushed into the latency
//              pipeline. On back-to-back write (cycle N) followed by read
//              (cycle N+1) to the same address, the read returns the newly
//              written word (new-data visibility across consecutive edges).
//
// Reset Behavior:
//              Active-high synchronous reset (rst) clears ONLY control and
//              output pipeline registers (rdata, rvalid, addr_err, and read
//              latency pipeline). It does NOT clear the memory array, matching
//              real synchronous SRAM hardware.
//
// Synthesis vs. Simulation Separation:
//              All operational logic is synthesizable Verilog-2001. Optional
//              simulation initialization (INIT_ZERO / INIT_FILE) and parameter
//              checks are explicitly isolated inside `ifndef SYNTHESIS blocks.
// ============================================================================

`timescale 1ns/1ps

module sram_model #(
    parameter integer DATA_WIDTH   = 32,
    parameter integer ADDR_WIDTH   = 8,
    parameter integer MEM_DEPTH    = 256,
    parameter integer READ_LATENCY = 1,
    parameter         INIT_FILE    = "",
    parameter integer INIT_ZERO    = 1
) (
    input  wire                      clk,       // System clock (posedge triggered)
    input  wire                      rst,       // Active-high sync reset (regs only)
    input  wire                      cs,        // Active-high chip select
    input  wire                      we,        // Active-high write enable
    input  wire                      re,        // Active-high read enable
    input  wire [ADDR_WIDTH-1:0]     addr,      // Word address
    input  wire [DATA_WIDTH-1:0]     wdata,     // Write data word
    input  wire [(DATA_WIDTH/8)-1:0] be,        // Active-high byte-enable strobes
    output reg  [DATA_WIDTH-1:0]     rdata,     // Synchronous read data output
    output reg                       rvalid,    // 1 when rdata carries a valid read
    output reg                       addr_err   // 1 on OOR address or we&&re conflict
);

    // ------------------------------------------------------------------------
    // Derived Constants
    // ------------------------------------------------------------------------
    localparam integer           BYTE_EN_W   = DATA_WIDTH / 8;
    localparam [ADDR_WIDTH:0]    MEM_DEPTH_U = MEM_DEPTH;

    // ------------------------------------------------------------------------
    // Memory Storage Array (NOT reset on rst)
    // ------------------------------------------------------------------------
    reg [DATA_WIDTH-1:0] mem [0:MEM_DEPTH-1];

    // ------------------------------------------------------------------------
    // Request Qualification (Synthesizable)
    // Compares zero-extended addr against MEM_DEPTH_U to support both
    // power-of-two and non-power-of-two MEM_DEPTH values without aliasing.
    // ------------------------------------------------------------------------
    wire addr_in_range;
    wire rw_conflict;
    wire valid_write;
    wire valid_read;
    wire req_error;

    assign addr_in_range = ({1'b0, addr} < MEM_DEPTH_U);
    assign rw_conflict   = cs && we && re;
    assign valid_write   = cs && we && !re && addr_in_range;
    assign valid_read    = cs && re && !we && addr_in_range;
    assign req_error     = cs && (we || re) && (!addr_in_range || rw_conflict);

    // ------------------------------------------------------------------------
    // Synchronous Byte-Enable Write Logic (Synthesizable Verilog-2001)
    // Uses indexed part-select (b*8 +: 8) to update only enabled byte lanes.
    // ------------------------------------------------------------------------
    integer b;
    always @(posedge clk) begin
        if (!rst && valid_write) begin
            for (b = 0; b < BYTE_EN_W; b = b + 1) begin
                if (be[b]) begin
                    mem[addr][b*8 +: 8] <= wdata[b*8 +: 8];
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // Registered Error Flag (Synthesizable)
    // 1-cycle registered pulse aligned with the clock edge of the bad request.
    // ------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            addr_err <= 1'b0;
        end else begin
            addr_err <= req_error;
        end
    end

    // ------------------------------------------------------------------------
    // Synchronous Read Path with Configurable READ_LATENCY (>= 1 cycle)
    //   READ_LATENCY == 1: valid_read sampled on edge N appears after edge N
    //   READ_LATENCY == L: valid_read sampled on edge N appears after edge N+L-1
    // Invalid / conflicting reads drive 0 and rvalid=0 into the pipeline.
    // ------------------------------------------------------------------------
    generate
        if (READ_LATENCY == 1) begin : gen_lat1
            always @(posedge clk) begin
                if (rst) begin
                    rdata  <= {DATA_WIDTH{1'b0}};
                    rvalid <= 1'b0;
                end else if (valid_read) begin
                    rdata  <= mem[addr];
                    rvalid <= 1'b1;
                end else begin
                    rdata  <= {DATA_WIDTH{1'b0}};
                    rvalid <= 1'b0;
                end
            end
        end else begin : gen_lat_n
            reg [DATA_WIDTH-1:0] rd_pipe_data  [0:READ_LATENCY-2];
            reg                  rd_pipe_valid [0:READ_LATENCY-2];
            integer p;

            always @(posedge clk) begin
                if (rst) begin
                    for (p = 0; p < READ_LATENCY - 1; p = p + 1) begin
                        rd_pipe_data[p]  <= {DATA_WIDTH{1'b0}};
                        rd_pipe_valid[p] <= 1'b0;
                    end
                    rdata  <= {DATA_WIDTH{1'b0}};
                    rvalid <= 1'b0;
                end else begin
                    // Stage 0 samples the SRAM array
                    if (valid_read) begin
                        rd_pipe_data[0]  <= mem[addr];
                        rd_pipe_valid[0] <= 1'b1;
                    end else begin
                        rd_pipe_data[0]  <= {DATA_WIDTH{1'b0}};
                        rd_pipe_valid[0] <= 1'b0;
                    end

                    // Intermediate delay stages
                    for (p = 1; p < READ_LATENCY - 1; p = p + 1) begin
                        rd_pipe_data[p]  <= rd_pipe_data[p-1];
                        rd_pipe_valid[p] <= rd_pipe_valid[p-1];
                    end

                    // Final output stage
                    rdata  <= rd_pipe_data[READ_LATENCY-2];
                    rvalid <= rd_pipe_valid[READ_LATENCY-2];
                end
            end
        end
    endgenerate

    // ------------------------------------------------------------------------
    // Simulation-Only Initialization and Parameter Sanity Checks
    // Excluded during synthesis via `ifndef SYNTHESIS.
    // ------------------------------------------------------------------------
`ifndef SYNTHESIS
    integer idx;
    initial begin
        if ((DATA_WIDTH < 8) || ((DATA_WIDTH % 8) != 0)) begin
            $display("[SRAM_PARAM_ERR] DATA_WIDTH (%0d) must be a positive multiple of 8.", DATA_WIDTH);
            $finish(1);
        end
        if (READ_LATENCY < 1) begin
            $display("[SRAM_PARAM_ERR] READ_LATENCY (%0d) must be >= 1.", READ_LATENCY);
            $finish(1);
        end
        if ((MEM_DEPTH < 1) || (MEM_DEPTH > (1 << ADDR_WIDTH))) begin
            $display("[SRAM_PARAM_ERR] MEM_DEPTH (%0d) must be in [1, %0d] for ADDR_WIDTH=%0d.",
                     MEM_DEPTH, (1 << ADDR_WIDTH), ADDR_WIDTH);
            $finish(1);
        end

        if (INIT_ZERO != 0) begin
            for (idx = 0; idx < MEM_DEPTH; idx = idx + 1) begin
                mem[idx] = {DATA_WIDTH{1'b0}};
            end
        end

        if (INIT_FILE != "") begin
            $readmemh(INIT_FILE, mem);
        end
    end
`endif

endmodule
