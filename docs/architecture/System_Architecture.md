# System Architecture — Advanced Parameterized SRAM Controller

## 1. Project Purpose

The **Advanced Parameterized SRAM Controller** sits between a host/bus master (e.g., a CPU, DMA engine, or verification driver) and a synchronous single-port SRAM array. Instead of forcing the host to manage SRAM timing, read latency, burst addressing, byte lanes, or request conflicts directly, the controller handles all of those responsibilities behind clean `valid`/`ready` handshake interfaces.

> **Beginner Note — Why do we need an SRAM controller?**
> Raw SRAM chips/models are strict about timing: you must hold address, data, and enable signals on exact clock edges, wait `READ_LATENCY` cycles before read data arrives, and never overwrite data before the memory finishes. Adding **FIFOs** lets the host push/pull data smoothly (decoupling timing), a **Burst Engine** streams many consecutive words from a single command (higher throughput), and an **Arbiter + FSM** resolves simultaneous read/write requests safely without losing data.

---

## 2. High-Level Block Diagram

```mermaid
flowchart LR
    subgraph HOST["Host / Bus Master (or Testbench Driver)"]
        WR_REQ["Write Cmd Channel\nvalid / ready / addr / len"]
        WR_DAT["Write Data Channel\nvalid / ready / data / strb"]
        RD_REQ["Read Cmd Channel\nvalid / ready / addr / len"]
        RD_DAT["Read Data Channel\nvalid / ready / data"]
        STAT["Status & Error Monitor\nbusy / cmd_done / error_*"]
    end

    subgraph CTRL_TOP["sram_controller_top (Synthesizable RTL)"]
        WR_FIFO["sync_fifo (u_wr_fifo)\nPacks {strb, wdata}"]
        RD_FIFO["sync_fifo (u_rd_fifo)\nBuffers rdata"]
        FSM["sram_controller_fsm\n(u_fsm)\nArbiter + Protocol FSM"]
        BURST["burst_engine\n(u_burst)\nAddr Gen + Bounds Check"]
    end

    subgraph MEM["External / Memory Model (Stage 2)"]
        SRAM["sram_model\n(Parameterized Sync SRAM\nByte Enables + Latency)"]
    end

    WR_DAT -->|push| WR_FIFO
    WR_REQ --> FSM
    RD_REQ --> FSM

    WR_FIFO -->|pop / empty / full| FSM
    WR_FIFO -->|"{strb, wdata}"| SRAM

    FSM -->|start / advance / type| BURST
    BURST -->|curr_addr / beat_done / err| FSM
    BURST -->|sram_addr| SRAM

    FSM -->|sram_cs / sram_we / sram_re| SRAM
    SRAM -->|sram_rdata / rvalid| RD_FIFO
    RD_FIFO -->|pop / empty / full| RD_DAT
    RD_FIFO -->|almost_full / full| FSM
    FSM --> STAT
```

---

## 3. Separation of Synthesizable RTL vs. Simulation Code

A key ASIC/FPGA best practice is **never mixing behavioral simulation code into the synthesizable controller**:

| Layer | Module / File | Planned Stage | Synthesizable? | Role |
| :--- | :--- | :---: | :---: | :--- |
| Memory Model | `rtl/memory/sram_model.v` | Stage 2 | Behavioral / FPGA BRAM-style (with optional `$readmemh` sim init) | Models synchronous single-port SRAM with configurable `READ_LATENCY` and byte enables |
| Buffering | `rtl/fifo/sync_fifo.v` | Stage 3 | **Yes** (Verilog-2001) | Parameterized synchronous FIFO used for both Write and Read data paths |
| Control | `rtl/control/sram_controller_fsm.v` | Stage 4 | **Yes** (Verilog-2001) | Request arbiter, main controller FSM, FIFO control, latency tracker, error handler |
| Burst Engine | `rtl/core/burst_engine.v` | Stage 5 | **Yes** (Verilog-2001) | Burst start-address latching, sequential address generation, beat counting, boundary checks |
| Controller Top | `rtl/core/sram_controller_top.v` | Stage 6 | **Yes** (Verilog-2001) | Connects `u_wr_fifo`, `u_rd_fifo`, `u_fsm`, `u_burst`, `rd_out_valid_r` read adapter, and exposes clean SRAM bus ports |
| Integration Testbench | `testbench/integration/sram_controller_top_tb.v` | Stage 6 | Simulation-only | Connects `sram_controller_top` to external `sram_model` for full-system integration verification |

> **Why separate `sram_controller_top` from `sram_model`?**
> In a real chip or FPGA, the SRAM is either a vendor hard macro (BRAM / ASIC SRAM compiler macro) or an off-chip device. Keeping the controller's SRAM pins exposed at the top level makes it immediately reusable with any real SRAM macro or simulation model.

---

## 4. Planned Module Hierarchy

```text
sram_controller_top               (rtl/core/sram_controller_top.v)
├── u_wr_fifo : sync_fifo         (rtl/fifo/sync_fifo.v)          [width = DATA_WIDTH + BYTE_EN_W]
├── u_rd_fifo : sync_fifo         (rtl/fifo/sync_fifo.v)          [width = DATA_WIDTH]
├── u_fsm     : sram_controller_fsm (rtl/control/sram_controller_fsm.v)
└── u_burst   : burst_engine      (rtl/core/burst_engine.v)

Connected externally in testbenches / system wrapper:
└── u_sram    : sram_model        (rtl/memory/sram_model.v)
```

> **Stage 5 Architecture Update:** To preserve the single-beat Stage 4 `sram_controller_fsm` untouched, `burst_engine` sits directly **in front of** `u_fsm` as a burst-to-single-beat coordinator: it accepts `cmd_valid/ready/is_write/addr/len`, packs write beats into `u_wr_fifo`, atomically validates the entire burst range, and issues one beat at a time through `u_fsm` until `burst_done` or `burst_error`.
>
> **Stage 6 Integration Update (`rtl/core/sram_controller_top.v`):**
> - **Unified Host Command Interface:** Exposes the Stage 5 `burst_engine` command channel (`cmd_valid`, `cmd_ready`, `cmd_is_write`, `cmd_addr`, `cmd_len`) directly to the host, keeping `u_burst`, `u_wr_fifo`, `u_rd_fifo`, and `u_fsm` cleanly encapsulated while `sram_model` remains strictly **external**.
> - **Read-Data Valid/Ready Adapter (`rd_out_valid_r`):** Because `sync_fifo` uses a synchronous 1-cycle registered `rd_data` output, a 1-bit `rd_out_valid_r` tracker drives `rd_data_valid` using `rd_fifo_rd_en = !rd_fifo_empty && (!rd_out_valid_r || rd_data_ready)`. This eliminates bubble cycles during continuous draining and holds the current read word safely under `rd_data_ready == 0` backpressure.
> - **Aborted-Transaction Recovery:** Command-validation errors (`ERR_ADDR_OOR`, `ERR_BURST_BOUNDARY`, `ERR_BURST_LEN`) are rejected before beat 0, pulse `burst_error` for 1 cycle, and auto-recover to idle. Because `sync_fifo` has no dedicated flush port, recovering from a mid-burst read abort that leaves unread words in `u_rd_fifo` uses active-high synchronous `rst` — which clears the controller and both FIFOs while committed `sram_model` contents remain preserved.

---

## 5. Clock and Reset Architecture

- **Clock domain:** Single synchronous clock domain (`clk`), all sequential elements triggered on `posedge clk`.
  - *Beginner Note:* Keeping everything in one clock domain avoids Clock Domain Crossing (CDC) metastability bugs. Multi-clock async FIFOs can be a future extension.
- **Reset strategy:** **Active-high synchronous reset (`rst`)** sampled on `posedge clk`.
  - Consistent with standard FPGA/ASIC synchronous design practices and avoids asynchronous reset release timing hazards.
  - All FSM state registers, FIFO pointers/occupancy counters, burst counters, error flags, and `last_grant` arbitration state reset deterministically to known values.
  - Memory contents in `sram_model` are **not** wiped on every reset cycle (real SRAMs retain state across controller resets); deterministic initialization is handled separately at simulation start (`initial` zero-fill or optional `INIT_FILE`).

---

## 6. Key Data Flows

### 6.1 Write Transaction Flow (Single or Burst)
1. Host pushes 1 or more `{wr_strb, wr_data}` beats into the Write FIFO (`wr_data_valid && wr_data_ready`).
2. Host submits a write command (`wr_req_valid`, `wr_req_addr`, `wr_req_len`).
3. Arbiter grants write access and FSM enters `ST_DECODE`.
4. `burst_engine` checks start address and burst boundary (`wr_req_addr + (wr_req_len + 1) <= SRAM_DEPTH`).
5. On error, FSM jumps to `ST_ERROR`, raises `error_valid` + `error_code`, and suppresses SRAM writes.
6. On valid command, for each beat: FSM waits if Write FIFO is empty (`ST_WR_WAIT_DATA`), then pops one `{strb, data}` beat and issues a synchronous SRAM write (`ST_WR_ISSUE`).
7. When the final beat completes, FSM asserts `cmd_done` for 1 cycle (`ST_DONE`) and returns to `ST_IDLE`.

### 6.2 Read Transaction Flow (Single or Burst)
1. Host submits a read command (`rd_req_valid`, `rd_req_addr`, `rd_req_len`).
2. Arbiter grants read access and FSM enters `ST_DECODE`.
3. `burst_engine` validates address and burst boundary.
4. For each beat: FSM checks that Read FIFO is not full (`!rd_fifo_full`) before issuing an SRAM read (`ST_RD_ISSUE`).
5. After `READ_LATENCY` clock cycles (`ST_RD_WAIT_LAT`), returning `sram_rdata` is pushed into the Read FIFO.
6. Host drains words independently via `rd_data_valid && rd_data_ready` (backpressure never drops read data because the controller pauses before overflowing `u_rd_fifo`).
7. When the final beat is pushed to `u_rd_fifo`, FSM asserts `cmd_done` (`ST_DONE`) and returns to `ST_IDLE`.

---

## 7. Key Engineering Decisions (and Beginner Explanations)

| Decision | Choice | Why |
| :--- | :--- | :--- |
| **Coding standard** | Synthesizable Verilog-2001 for RTL; `-g2012` allowed in testbenches | Maximizes compatibility across Icarus Verilog 12.0, Yosys, Vivado, and Quartus |
| **Handshake style** | `valid` / `ready` (AXI-stream-like) | Standard industry pattern; transfer happens iff `valid && ready` on `posedge clk` |
| **FIFO packing** | Write FIFO stores `{wr_strb, wr_data}` together | Guarantees byte enables stay perfectly aligned with their matching data word |
| **Read latency** | Parameterized `READ_LATENCY >= 1` | Real synchronous SRAMs never return data on the same edge; modeling latency exercises real controller timing |
| **Default arbitration** | Round-robin (`ARB_MODE = 0`) | Prevents starvation when both read and write requests arrive continuously |
| **Byte enables** | Active-high `wr_strb[DATA_WIDTH/8 - 1:0]` | Allows partial-word updates (e.g., writing 1 byte inside a 32-bit word) |

---

## 8. Unresolved Engineering Decisions (To Confirm Before/During Later Stages)

1. **Error clearing mechanism (Stage 4):** Should `error_valid`/`error_code` be a **1-cycle pulse** (auto-clear after `ST_ERROR`) or **sticky** until an explicit `error_clear` input is pulsed? *(Default recommendation: 1-cycle pulse on `ST_ERROR` plus optional sticky shadow flag if desired.)*
2. **Write command acceptance vs. Write FIFO preload (Stage 4/5):** Can a write command be accepted while the Write FIFO is empty (controller waits in `ST_WR_WAIT_DATA`), or must at least 1 beat already be queued? *(Default recommendation: allow acceptance while empty and wait cleanly in `ST_WR_WAIT_DATA`, which handles slow producers naturally.)*
3. **Read pipelining (Stage 5):** Should burst reads issue **one beat at a time** (wait `READ_LATENCY` per beat — simpler, deterministic, easier to verify) or **fully pipelined** (1 read issued per cycle with an in-flight shift register — higher throughput)? *(Default recommendation: start with single-beat-in-flight in Stage 4/5 or pipelined valid-tag shift register if throughput comparison is desired in Stage 8!)*
4. **Partial final bursts (Stage 5):** Should the protocol support dynamic early burst termination (`wr_last` / `abort`) or represent arbitrary lengths (`1` to `MAX_BURST_LEN`) directly via `len`? *(Recommended: support every length `1..MAX_BURST_LEN` directly via `len` and `wr_strb` masking on the final beat; document clearly.)*
5. **FIFO depth non-power-of-two (Stage 3):** Should `sync_fifo` strictly require `FIFO_DEPTH` to be a power of 2 (simpler wrap pointers) or support arbitrary depths via wrap-around modulo logic? *(Recommended: support power-of-2 as documented constraint, adding simulation-time parameter check in Stage 3.)*
6. **Memory initialization file default (Stage 2):** Empty string `""` (zero-fill) by default, with optional `INIT_FILE` override for simulation programs.
