// ============================================================================
// Module:      sram_controller_fsm
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 4 — SRAM Controller FSM and Request Arbitration
// Description: Synthesizable 8-state finite-state machine coordinating single
//              read/write host requests, configurable arbitration (Round-Robin,
//              Read-Priority, Write-Priority), synchronous Write/Read FIFOs
//              (Stage 3 sync_fifo), and parameterized synchronous SRAM
//              (Stage 2 sram_model) with configurable READ_LATENCY.
//
// Arbitration Policy (when both wr_req_valid and rd_req_valid are high in IDLE):
//   - ARB_MODE == 0 (Round-Robin, default):
//       If last_grant_is_wr == 1 -> grant READ; else grant WRITE.
//       Prevents starvation under sustained concurrent requests.
//   - ARB_MODE == 1 (Read-Priority):
//       Always grant READ over WRITE.
//   - ARB_MODE == 2 (Write-Priority):
//       Always grant WRITE over READ.
//   Priority state (last_grant_is_wr) updates on ST_DONE and ST_ERROR.
//
// FIFO Timing Compatibility (sync_fifo synchronous registered rd_data):
//   - Write path asserts wr_fifo_rd_en in ST_DECODE (or ST_WR_WAIT_DATA),
//     so {strb, wdata} is valid on wr_fifo_rd_data during ST_WR_ISSUE.
//   - Read path checks !rd_fifo_full before asserting sram_re in ST_RD_ISSUE
//     (single-beat-in-flight reservation), guaranteeing returning sram_rvalid
//     data can never overflow the Read FIFO.
//
// Error Handling:
//   - Invalid address (addr >= MEM_DEPTH) transitions to ST_ERROR with
//     error_code = ERR_ADDR_OOR (3'b001); NO SRAM access occurs.
//   - Missing/delayed sram_rvalid past READ_LATENCY or sram_addr_err raises
//     ERR_PROTOCOL (3'b110) and enters ST_ERROR (deadlock prevention).
//   - error_valid and error_code pulse for 1 cycle in ST_ERROR, then auto-
//     recover cleanly to ST_IDLE.
//   - Illegal FSM state encoding safely recovers to ST_IDLE.
//
// Standards:   Synthesizable Verilog-2001 (compatible with Icarus Verilog
//              -g2005 / -g2012, Yosys, Vivado, Quartus).
// ============================================================================

`timescale 1ns/1ps

module sram_controller_fsm #(
    parameter integer DATA_WIDTH   = 32,
    parameter integer ADDR_WIDTH   = 8,
    parameter integer MEM_DEPTH    = 256,
    parameter integer READ_LATENCY = 1,
    parameter integer ARB_MODE     = 0   // 0=Round-Robin, 1=Read-Prio, 2=Write-Prio
) (
    input  wire                                       clk,
    input  wire                                       rst,

    // Write request channel (valid/ready handshake)
    input  wire                                       wr_req_valid,
    output reg                                        wr_req_ready,
    input  wire [ADDR_WIDTH-1:0]                      wr_req_addr,

    // Read request channel (valid/ready handshake)
    input  wire                                       rd_req_valid,
    output reg                                        rd_req_ready,
    input  wire [ADDR_WIDTH-1:0]                      rd_req_addr,

    // Write FIFO interface (packs {strb, wdata})
    output reg                                        wr_fifo_rd_en,
    input  wire [DATA_WIDTH+(DATA_WIDTH/8)-1:0]       wr_fifo_rd_data,
    input  wire                                       wr_fifo_empty,

    // Read FIFO interface
    output reg                                        rd_fifo_wr_en,
    output reg  [DATA_WIDTH-1:0]                      rd_fifo_wr_data,
    input  wire                                       rd_fifo_full,

    // External SRAM interface (matches Stage 2 sram_model.v)
    output reg                                        sram_cs,
    output reg                                        sram_we,
    output reg                                        sram_re,
    output reg  [ADDR_WIDTH-1:0]                      sram_addr,
    output reg  [DATA_WIDTH-1:0]                      sram_wdata,
    output reg  [(DATA_WIDTH/8)-1:0]                  sram_be,
    input  wire [DATA_WIDTH-1:0]                      sram_rdata,
    input  wire                                       sram_rvalid,
    input  wire                                       sram_addr_err,

    // Status, completion, and error reporting
    output wire                                       busy,
    output reg                                        cmd_done,
    output wire                                       active_is_write,
    output reg                                        error_valid,
    output reg  [2:0]                                 error_code,
    output wire [2:0]                                 fsm_state
);

    // ------------------------------------------------------------------------
    // Constants
    // ------------------------------------------------------------------------
    localparam integer           BYTE_EN_W   = DATA_WIDTH / 8;
    localparam [ADDR_WIDTH:0]    MEM_DEPTH_U = MEM_DEPTH;

    // 8-State FSM Encodings (matches FSM_and_Error_Handling_Spec.md)
    localparam [2:0] ST_IDLE         = 3'b000;
    localparam [2:0] ST_DECODE       = 3'b001;
    localparam [2:0] ST_WR_WAIT_DATA = 3'b010;
    localparam [2:0] ST_WR_ISSUE     = 3'b011;
    localparam [2:0] ST_RD_ISSUE     = 3'b100;
    localparam [2:0] ST_RD_WAIT_LAT  = 3'b101;
    localparam [2:0] ST_DONE         = 3'b110;
    localparam [2:0] ST_ERROR        = 3'b111;

    // Error Codes (matches FSM_and_Error_Handling_Spec.md)
    localparam [2:0] ERR_NONE        = 3'b000;
    localparam [2:0] ERR_ADDR_OOR    = 3'b001;
    localparam [2:0] ERR_PROTOCOL    = 3'b110;

    // Verilog-2001 ceiling log2 helper for latency counter width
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

    localparam integer LAT_CNT_W = (READ_LATENCY <= 2) ? 1 : clog2(READ_LATENCY);

    // ------------------------------------------------------------------------
    // Sequential State & Datapath Registers
    // ------------------------------------------------------------------------
    reg [2:0]            state;
    reg [2:0]            next_state;

    reg                  last_grant_is_wr;
    reg                  active_is_wr_r;
    reg [ADDR_WIDTH-1:0] active_addr_r;
    reg [2:0]            err_code_r;
    reg [LAT_CNT_W-1:0]  lat_cnt;

    wire                 addr_in_range;
    assign addr_in_range   = ({1'b0, active_addr_r} < MEM_DEPTH_U);
    assign busy            = (state != ST_IDLE);
    assign active_is_write = active_is_wr_r;
    assign fsm_state       = state;

    // ------------------------------------------------------------------------
    // Arbitration Grant Decision (Combinational in ST_IDLE)
    // Mutually exclusive: grant_wr and grant_rd are never both 1.
    // ------------------------------------------------------------------------
    reg grant_wr;
    reg grant_rd;

    always @(*) begin
        grant_wr = 1'b0;
        grant_rd = 1'b0;

        if (state == ST_IDLE) begin
            if (wr_req_valid && rd_req_valid) begin
                if (ARB_MODE == 1) begin
                    grant_rd = 1'b1; // Read-Priority
                end else if (ARB_MODE == 2) begin
                    grant_wr = 1'b1; // Write-Priority
                end else begin
                    // Round-Robin (default): alternate from last_grant_is_wr
                    if (last_grant_is_wr) begin
                        grant_rd = 1'b1;
                    end else begin
                        grant_wr = 1'b1;
                    end
                end
            end else if (rd_req_valid) begin
                grant_rd = 1'b1;
            end else if (wr_req_valid) begin
                grant_wr = 1'b1;
            end
        end
    end

    // ------------------------------------------------------------------------
    // Combinational Next-State & Output Decode Logic (No Latches)
    // ------------------------------------------------------------------------
    always @(*) begin
        next_state      = ST_IDLE;
        wr_req_ready    = 1'b0;
        rd_req_ready    = 1'b0;
        wr_fifo_rd_en   = 1'b0;
        rd_fifo_wr_en   = 1'b0;
        rd_fifo_wr_data = {DATA_WIDTH{1'b0}};
        sram_cs         = 1'b0;
        sram_we         = 1'b0;
        sram_re         = 1'b0;
        sram_addr       = active_addr_r;
        sram_wdata      = {DATA_WIDTH{1'b0}};
        sram_be         = {BYTE_EN_W{1'b0}};
        cmd_done        = 1'b0;
        error_valid     = 1'b0;
        error_code      = ERR_NONE;

        case (state)
            ST_IDLE: begin
                if (grant_wr) begin
                    wr_req_ready = 1'b1;
                    next_state   = ST_DECODE;
                end else if (grant_rd) begin
                    rd_req_ready = 1'b1;
                    next_state   = ST_DECODE;
                end else begin
                    next_state   = ST_IDLE;
                end
            end

            ST_DECODE: begin
                if (!addr_in_range) begin
                    next_state = ST_ERROR;
                end else if (active_is_wr_r) begin
                    if (!wr_fifo_empty) begin
                        // Pop {strb, wdata} now; valid on wr_fifo_rd_data next cycle
                        wr_fifo_rd_en = 1'b1;
                        next_state    = ST_WR_ISSUE;
                    end else begin
                        next_state    = ST_WR_WAIT_DATA;
                    end
                end else begin
                    next_state = ST_RD_ISSUE;
                end
            end

            ST_WR_WAIT_DATA: begin
                if (!wr_fifo_empty) begin
                    wr_fifo_rd_en = 1'b1;
                    next_state    = ST_WR_ISSUE;
                end else begin
                    next_state    = ST_WR_WAIT_DATA;
                end
            end

            ST_WR_ISSUE: begin
                // Unpack {strb, wdata} from synchronous Write FIFO output
                sram_cs    = 1'b1;
                sram_we    = 1'b1;
                sram_re    = 1'b0;
                sram_addr  = active_addr_r;
                sram_wdata = wr_fifo_rd_data[DATA_WIDTH-1:0];
                sram_be    = wr_fifo_rd_data[DATA_WIDTH +: BYTE_EN_W];
                next_state = ST_DONE;
            end

            ST_RD_ISSUE: begin
                // Space reservation: issue read only when Read FIFO is not full
                if (!rd_fifo_full) begin
                    sram_cs    = 1'b1;
                    sram_re    = 1'b1;
                    sram_we    = 1'b0;
                    sram_addr  = active_addr_r;
                    next_state = ST_RD_WAIT_LAT;
                end else begin
                    next_state = ST_RD_ISSUE;
                end
            end

            ST_RD_WAIT_LAT: begin
                if (sram_addr_err) begin
                    next_state = ST_ERROR;
                end else if (sram_rvalid) begin
                    rd_fifo_wr_en   = 1'b1;
                    rd_fifo_wr_data = sram_rdata;
                    next_state      = ST_DONE;
                end else if (lat_cnt == {LAT_CNT_W{1'b0}}) begin
                    // Timeout guard prevents indefinite hang on missing rvalid
                    next_state = ST_ERROR;
                end else begin
                    next_state = ST_RD_WAIT_LAT;
                end
            end

            ST_DONE: begin
                cmd_done   = 1'b1;
                next_state = ST_IDLE;
            end

            ST_ERROR: begin
                error_valid = 1'b1;
                error_code  = err_code_r;
                next_state  = ST_IDLE;
            end

            default: begin
                // Safe recovery from any illegal state encoding
                next_state = ST_IDLE;
            end
        endcase
    end

    // ------------------------------------------------------------------------
    // Sequential State and Context Registers (Active-High Synchronous Reset)
    // ------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            state            <= ST_IDLE;
            last_grant_is_wr <= 1'b1; // First RR tie grants READ deterministically
            active_is_wr_r   <= 1'b0;
            active_addr_r    <= {ADDR_WIDTH{1'b0}};
            err_code_r       <= ERR_NONE;
            lat_cnt          <= {LAT_CNT_W{1'b0}};
        end else begin
            state <= next_state;

            // Latch granted request metadata
            if (state == ST_IDLE) begin
                if (grant_wr) begin
                    active_is_wr_r <= 1'b1;
                    active_addr_r  <= wr_req_addr;
                    err_code_r     <= ERR_NONE;
                end else if (grant_rd) begin
                    active_is_wr_r <= 1'b0;
                    active_addr_r  <= rd_req_addr;
                    err_code_r     <= ERR_NONE;
                end
            end

            // Latch error code before entering ST_ERROR
            if ((state == ST_DECODE) && !addr_in_range) begin
                err_code_r <= ERR_ADDR_OOR;
            end else if ((state == ST_RD_WAIT_LAT) &&
                         (sram_addr_err || (!sram_rvalid && (lat_cnt == {LAT_CNT_W{1'b0}})))) begin
                err_code_r <= ERR_PROTOCOL;
            end

            // Latency counter management for SRAM read response wait
            if ((state == ST_RD_ISSUE) && !rd_fifo_full) begin
                lat_cnt <= READ_LATENCY - 1;
            end else if ((state == ST_RD_WAIT_LAT) && !sram_rvalid && (lat_cnt != {LAT_CNT_W{1'b0}})) begin
                lat_cnt <= lat_cnt - {{(LAT_CNT_W-1){1'b0}}, 1'b1};
            end

            // Update arbitration priority pointer upon transaction exit
            if ((state == ST_DONE) || (state == ST_ERROR)) begin
                last_grant_is_wr <= active_is_wr_r;
                err_code_r       <= ERR_NONE;
            end
        end
    end

    // ------------------------------------------------------------------------
    // Simulation-Only Parameter Checks
    // ------------------------------------------------------------------------
`ifndef SYNTHESIS
    initial begin
        if ((DATA_WIDTH < 8) || ((DATA_WIDTH % 8) != 0)) begin
            $display("[FSM_PARAM_ERR] DATA_WIDTH (%0d) must be a multiple of 8.", DATA_WIDTH);
            $finish(1);
        end
        if (READ_LATENCY < 1) begin
            $display("[FSM_PARAM_ERR] READ_LATENCY (%0d) must be >= 1.", READ_LATENCY);
            $finish(1);
        end
        if ((MEM_DEPTH < 1) || (MEM_DEPTH > (1 << ADDR_WIDTH))) begin
            $display("[FSM_PARAM_ERR] MEM_DEPTH (%0d) out of range for ADDR_WIDTH=%0d.",
                     MEM_DEPTH, ADDR_WIDTH);
            $finish(1);
        end
        if ((ARB_MODE < 0) || (ARB_MODE > 2)) begin
            $display("[FSM_PARAM_ERR] ARB_MODE (%0d) must be 0 (RR), 1 (RD), or 2 (WR).", ARB_MODE);
            $finish(1);
        end
    end
`endif

endmodule
