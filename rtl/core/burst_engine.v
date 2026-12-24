// ============================================================================
// Module:      burst_engine
// Project:     Advanced Parameterized SRAM Controller
// Stage:       Stage 5 — Advanced Burst Transaction Engine
// Description: Reusable, parameterized burst transaction coordinator sitting
//              in front of the single-beat Stage 4 sram_controller_fsm.
//              Accepts host burst read/write commands (beats = cmd_len + 1),
//              validates burst length and full address range atomically before
//              beat 0 using wide overflow-safe arithmetic, sequences individual
//              single-beat requests to the FSM without duplicate issuing,
//              forwards packed write beats {wr_strb, wr_data} to sync_fifo,
//              and terminates cleanly on completion or beat error.
//
// Burst Length Convention (Stage 1 Spec):
//              cmd_len == 0  -> 1 beat
//              cmd_len == 15 -> 16 beats
//              In general: total_beats = cmd_len + 1.
//
// Error Codes (matches FSM_and_Error_Handling_Spec.md):
//              3'b000 ERR_NONE           — No error
//              3'b001 ERR_ADDR_OOR       — Base address >= MEM_DEPTH
//              3'b010 ERR_BURST_BOUNDARY — Base + total_beats > MEM_DEPTH
//              3'b011 ERR_BURST_LEN      — total_beats > MAX_BURST_LEN
//              Other  — Forwarded fsm_error_code if a beat fails in FSM
//
// Standards:   Synthesizable Verilog-2001 (compatible with Icarus Verilog
//              -g2005 / -g2012, Yosys, Vivado, Quartus).
// ============================================================================

`timescale 1ns/1ps

module burst_engine #(
    parameter integer DATA_WIDTH    = 32,
    parameter integer ADDR_WIDTH    = 8,
    parameter integer MEM_DEPTH     = 256,
    parameter integer MAX_BURST_LEN = 16,
    parameter integer BURST_LEN_W   = 4
) (
    input  wire                                  clk,
    input  wire                                  rst,

    // Host burst command channel (valid/ready handshake)
    input  wire                                  cmd_valid,
    output wire                                  cmd_ready,
    input  wire                                  cmd_is_write,
    input  wire [ADDR_WIDTH-1:0]                 cmd_addr,
    input  wire [BURST_LEN_W-1:0]                cmd_len,

    // Host write-data beat channel (passed packed into Write FIFO)
    input  wire                                  wr_data_valid,
    output wire                                  wr_data_ready,
    input  wire [DATA_WIDTH-1:0]                 wr_data,
    input  wire [(DATA_WIDTH/8)-1:0]             wr_strb,

    // Write FIFO push interface
    output wire                                  wr_fifo_wr_en,
    output wire [DATA_WIDTH+(DATA_WIDTH/8)-1:0]  wr_fifo_wr_data,
    input  wire                                  wr_fifo_full,

    // Stage 4 Controller FSM single-beat command interface
    output wire                                  fsm_wr_req_valid,
    input  wire                                  fsm_wr_req_ready,
    output wire [ADDR_WIDTH-1:0]                 fsm_wr_req_addr,

    output wire                                  fsm_rd_req_valid,
    input  wire                                  fsm_rd_req_ready,
    output wire [ADDR_WIDTH-1:0]                 fsm_rd_req_addr,

    input  wire                                  fsm_cmd_done,
    input  wire                                  fsm_error_valid,
    input  wire [2:0]                            fsm_error_code,

    // Status, progress, and error reporting
    output wire                                  busy,
    output reg                                   burst_done,
    output reg                                   burst_error,
    output reg  [2:0]                            error_code,
    output wire [ADDR_WIDTH-1:0]                 curr_addr,
    output wire [BURST_LEN_W:0]                  beats_remaining,
    output wire [BURST_LEN_W:0]                  beats_completed,
    output wire                                  last_beat,
    output wire [2:0]                            burst_state
);

    // ------------------------------------------------------------------------
    // Constants & Overflow-Safe Calculation Width
    // ------------------------------------------------------------------------
    localparam integer MAX_W  = (ADDR_WIDTH > (BURST_LEN_W + 1)) ? ADDR_WIDTH : (BURST_LEN_W + 1);
    localparam integer CALC_W = MAX_W + 1;

    localparam [CALC_W-1:0] MEM_DEPTH_EXT     = MEM_DEPTH;
    localparam [CALC_W-1:0] MAX_BURST_LEN_EXT = MAX_BURST_LEN;

    // Burst Engine FSM States
    localparam [2:0] BST_IDLE      = 3'b000;
    localparam [2:0] BST_VALIDATE  = 3'b001;
    localparam [2:0] BST_ISSUE     = 3'b010;
    localparam [2:0] BST_WAIT_DONE = 3'b011;
    localparam [2:0] BST_DONE      = 3'b100;
    localparam [2:0] BST_ERROR     = 3'b101;

    // Error Codes (matches FSM_and_Error_Handling_Spec.md)
    localparam [2:0] ERR_NONE           = 3'b000;
    localparam [2:0] ERR_ADDR_OOR       = 3'b001;
    localparam [2:0] ERR_BURST_BOUNDARY = 3'b010;
    localparam [2:0] ERR_BURST_LEN      = 3'b011;

    localparam [BURST_LEN_W:0] ONE_BEAT = {{BURST_LEN_W{1'b0}}, 1'b1};

    // ------------------------------------------------------------------------
    // Write Data Beat -> Write FIFO Packing (Zero-Bubble Passthrough)
    // Backpressure propagates directly from wr_fifo_full -> wr_data_ready.
    // ------------------------------------------------------------------------
    assign wr_data_ready   = !wr_fifo_full;
    assign wr_fifo_wr_en   = wr_data_valid && !wr_fifo_full;
    assign wr_fifo_wr_data = {wr_strb, wr_data};

    // ------------------------------------------------------------------------
    // State & Burst Tracking Registers
    // ------------------------------------------------------------------------
    reg [2:0]            state;
    reg [2:0]            next_state;

    reg                  is_write_r;
    reg [ADDR_WIDTH-1:0] curr_addr_r;
    reg [BURST_LEN_W:0]  beats_rem_r;
    reg [BURST_LEN_W:0]  beats_done_r;
    reg [2:0]            err_code_r;

    // Wide zero-extended validation signals (prevents silent wrap-around)
    wire [CALC_W-1:0] addr_ext;
    wire [CALC_W-1:0] beats_ext;
    wire [CALC_W-1:0] end_addr_ext;
    wire              len_err;
    wire              addr_err;
    wire              bnd_err;

    assign addr_ext     = {{(CALC_W - ADDR_WIDTH){1'b0}}, curr_addr_r};
    assign beats_ext    = {{(CALC_W - (BURST_LEN_W + 1)){1'b0}}, beats_rem_r};
    assign end_addr_ext = addr_ext + beats_ext;

    assign len_err      = (beats_ext > MAX_BURST_LEN_EXT);
    assign addr_err     = (addr_ext >= MEM_DEPTH_EXT);
    assign bnd_err      = (end_addr_ext > MEM_DEPTH_EXT);

    // Output aliases
    assign cmd_ready       = (state == BST_IDLE);
    assign busy            = (state != BST_IDLE);
    assign fsm_wr_req_addr = curr_addr_r;
    assign fsm_rd_req_addr = curr_addr_r;
    assign curr_addr       = curr_addr_r;
    assign beats_remaining = beats_rem_r;
    assign beats_completed = beats_done_r;
    assign last_beat       = (beats_rem_r == ONE_BEAT) && (state != BST_IDLE);
    assign burst_state     = state;

    // AXI-safe VALID generation: purely state-driven, zero combinational path
    // from fsm_*_req_ready (prevents delta-cycle oscillation & deadlocks).
    assign fsm_wr_req_valid = (state == BST_ISSUE) &&  is_write_r;
    assign fsm_rd_req_valid = (state == BST_ISSUE) && !is_write_r;

    // ------------------------------------------------------------------------
    // Combinational Next-State & Output Logic (No Latches)
    // ------------------------------------------------------------------------
    always @(*) begin
        next_state       = BST_IDLE;
        burst_done       = 1'b0;
        burst_error      = 1'b0;
        error_code       = ERR_NONE;

        case (state)
            BST_IDLE: begin
                if (cmd_valid) begin
                    next_state = BST_VALIDATE;
                end else begin
                    next_state = BST_IDLE;
                end
            end

            BST_VALIDATE: begin
                if (len_err || addr_err || bnd_err) begin
                    next_state = BST_ERROR;
                end else begin
                    next_state = BST_ISSUE;
                end
            end

            BST_ISSUE: begin
                if (is_write_r) begin
                    if (fsm_wr_req_ready) begin
                        next_state = BST_WAIT_DONE;
                    end else begin
                        next_state = BST_ISSUE;
                    end
                end else begin
                    if (fsm_rd_req_ready) begin
                        next_state = BST_WAIT_DONE;
                    end else begin
                        next_state = BST_ISSUE;
                    end
                end
            end

            BST_WAIT_DONE: begin
                if (fsm_error_valid) begin
                    next_state = BST_ERROR;
                end else if (fsm_cmd_done) begin
                    if (beats_rem_r == ONE_BEAT) begin
                        next_state = BST_DONE;
                    end else begin
                        next_state = BST_ISSUE;
                    end
                end else begin
                    next_state = BST_WAIT_DONE;
                end
            end

            BST_DONE: begin
                burst_done = 1'b1;
                next_state = BST_IDLE;
            end

            BST_ERROR: begin
                burst_error = 1'b1;
                error_code  = err_code_r;
                next_state  = BST_IDLE;
            end

            default: begin
                // Safe recovery from illegal state encoding
                next_state = BST_IDLE;
            end
        endcase
    end

    // ------------------------------------------------------------------------
    // Sequential State, Address, Beat Counter, and Error Registers
    // ------------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            state        <= BST_IDLE;
            is_write_r   <= 1'b0;
            curr_addr_r  <= {ADDR_WIDTH{1'b0}};
            beats_rem_r  <= {(BURST_LEN_W+1){1'b0}};
            beats_done_r <= {(BURST_LEN_W+1){1'b0}};
            err_code_r   <= ERR_NONE;
        end else begin
            state <= next_state;

            if ((state == BST_IDLE) && cmd_valid) begin
                is_write_r   <= cmd_is_write;
                curr_addr_r  <= cmd_addr;
                beats_rem_r  <= {1'b0, cmd_len} + ONE_BEAT;
                beats_done_r <= {(BURST_LEN_W+1){1'b0}};
                err_code_r   <= ERR_NONE;
            end else if (state == BST_VALIDATE) begin
                if (len_err) begin
                    err_code_r <= ERR_BURST_LEN;
                end else if (addr_err) begin
                    err_code_r <= ERR_ADDR_OOR;
                end else if (bnd_err) begin
                    err_code_r <= ERR_BURST_BOUNDARY;
                end
            end else if (state == BST_WAIT_DONE) begin
                if (fsm_error_valid) begin
                    err_code_r <= fsm_error_code;
                end else if (fsm_cmd_done) begin
                    beats_done_r <= beats_done_r + ONE_BEAT;
                    if (beats_rem_r != ONE_BEAT) begin
                        curr_addr_r <= curr_addr_r + {{(ADDR_WIDTH-1){1'b0}}, 1'b1};
                        beats_rem_r <= beats_rem_r - ONE_BEAT;
                    end
                end
            end else if ((state == BST_DONE) || (state == BST_ERROR)) begin
                beats_rem_r <= {(BURST_LEN_W+1){1'b0}};
                err_code_r  <= ERR_NONE;
            end
        end
    end

    // ------------------------------------------------------------------------
    // Simulation-Only Parameter Checks
    // ------------------------------------------------------------------------
`ifndef SYNTHESIS
    initial begin
        if ((DATA_WIDTH < 8) || ((DATA_WIDTH % 8) != 0)) begin
            $display("[BURST_PARAM_ERR] DATA_WIDTH (%0d) must be a multiple of 8.", DATA_WIDTH);
            $finish(1);
        end
        if (MAX_BURST_LEN < 1) begin
            $display("[BURST_PARAM_ERR] MAX_BURST_LEN (%0d) must be >= 1.", MAX_BURST_LEN);
            $finish(1);
        end
        if ((MEM_DEPTH < 1) || (MEM_DEPTH > (1 << ADDR_WIDTH))) begin
            $display("[BURST_PARAM_ERR] MEM_DEPTH (%0d) out of range for ADDR_WIDTH=%0d.",
                     MEM_DEPTH, ADDR_WIDTH);
            $finish(1);
        end
    end
`endif

endmodule
