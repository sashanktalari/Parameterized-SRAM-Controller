# Interface, Parameter, and Protocol Specification

## 1. Parameter Specification

All modules are parameterized so the controller can be verified across multiple configurations (required for Stage 6 & Stage 8 regression).

| Parameter | Default | Allowed Values | Derived / Constraint | Description |
| :--- | :---: | :--- | :--- | :--- |
| `DATA_WIDTH` | `32` | `16`, `32`, `64` | Multiple of 8 | Data bus width in bits |
| `BYTE_EN_W` | `DATA_WIDTH/8` | `2`, `4`, `8` | `= DATA_WIDTH / 8` | Number of byte-enable lanes |
| `ADDR_WIDTH` | `8` | `4`–`16` | Word-address width | Width of `addr` ports |
| `SRAM_DEPTH` | `256` | `16`–`65536` | `<= 2**ADDR_WIDTH` | Number of `DATA_WIDTH`-bit words in SRAM |
| `READ_LATENCY` | `1` | `1`, `2`, `3`, `4` | `>= 1` | Cycles from `sram_re` edge to valid `sram_rdata` |
| `FIFO_DEPTH` | `16` | `4`, `8`, `16`, `32` | Power of 2, `>= 4` | Depth of both Write and Read synchronous FIFOs |
| `ALMOST_FULL_THRESH` | `FIFO_DEPTH - 2` | `1 .. FIFO_DEPTH-1` | `< FIFO_DEPTH` | Occupancy at or above which `almost_full = 1` |
| `ALMOST_EMPTY_THRESH` | `2` | `1 .. FIFO_DEPTH-1` | `> 0` | Occupancy at or below which `almost_empty = 1` |
| `MAX_BURST_LEN` | `16` | `2`, `4`, `8`, `16`, `32` | Power of 2 | Maximum beats per burst transaction |
| `BURST_LEN_W` | `4` | `>= 1` | `= log2(MAX_BURST_LEN)` | Bit width of `wr_req_len` / `rd_req_len` (`len+1` beats) |
| `ARB_MODE` | `0` | `0`, `1`, `2` | `0=RR`, `1=RD`, `2=WR` | Arbitration policy (Round-Robin default) |
| `INIT_FILE` | `""` | File path string | Simulation only | Optional `$readmemh` initialization for `sram_model` |

> **Beginner Note — Why encode burst length as `len + 1`?**
> A 4-bit signal `len` can represent 16 values (`0`–`15`). Encoding `beats = len + 1` lets us represent bursts of **1 to 16 beats** without wasting `0` on a useless "zero-beat burst" (just like AXI!).

---

## 2. Top-Level Controller Interface (`sram_controller_top` — Implemented in Stage 6)

> **Note:** In Stage 6 (`rtl/core/sram_controller_top.v`), the separate `wr_req_*`/`rd_req_*` channels from the Stage 1 draft were unified onto the approved Stage 5 `burst_engine` command interface (`cmd_valid`/`cmd_ready`/`cmd_is_write`/`cmd_addr`/`cmd_len`). External `sram_model` remains outside this synthesizable top-level module.

### 2.1 Parameters (`sram_controller_top`)
| Parameter | Default | Description |
| :--- | :---: | :--- |
| `DATA_WIDTH` | `32` | Data bus width in bits (`BYTE_EN_W = DATA_WIDTH / 8`) |
| `ADDR_WIDTH` | `8` | Word-address width in bits |
| `MEM_DEPTH` | `256` | Number of `DATA_WIDTH`-bit words in external SRAM (non-power-of-two allowed) |
| `READ_LATENCY` | `1` | Cycles from `sram_re` edge to valid `sram_rdata` |
| `FIFO_DEPTH` | `16` | Depth of both `u_wr_fifo` and `u_rd_fifo` (power of 2) |
| `ALMOST_FULL_THRESHOLD` | `FIFO_DEPTH - 2` | Occupancy at or above which `*_fifo_almost_full = 1` |
| `ALMOST_EMPTY_THRESHOLD` | `2` | Occupancy at or below which `*_fifo_almost_empty = 1` |
| `MAX_BURST_LEN` | `16` | Maximum beats allowed per burst |
| `BURST_LEN_W` | `4` | Width of `cmd_len` (`beats = cmd_len + 1`; wider values allow testing `ERR_BURST_LEN`) |
| `ARB_MODE` | `0` | Stage 4 FSM arbitration mode (`0`=RR, `1`=RD-priority, `2`=WR-priority) |

### 2.2 System Signals
| Port | Direction | Width | Description |
| :--- | :---: | :---: | :--- |
| `clk` | Input | 1 | System clock (rising-edge triggered) |
| `rst` | Input | 1 | Active-high synchronous reset (clears controller and both FIFOs; preserves external SRAM contents) |

### 2.3 Host Burst Command Channel (Host → Controller)
| Port | Direction | Width | Description |
| :--- | :---: | :---: | :--- |
| `cmd_valid` | Input | 1 | Host asserts to request a read or write burst |
| `cmd_ready` | Output | 1 | Controller asserts when `u_burst` is ready to accept a new command |
| `cmd_is_write` | Input | 1 | `1` = write burst, `0` = read burst |
| `cmd_addr` | Input | `ADDR_WIDTH` | Starting word address |
| `cmd_len` | Input | `BURST_LEN_W` | Burst length encoding (`beats = cmd_len + 1`) |

### 2.4 Host Write Data Stream Channel (Host → Write FIFO)
| Port | Direction | Width | Description |
| :--- | :---: | :---: | :--- |
| `wr_data_valid` | Input | 1 | Host has valid write beat |
| `wr_data_ready` | Output | 1 | Write FIFO has space (`!wr_fifo_full`) |
| `wr_data` | Input | `DATA_WIDTH` | Write payload word |
| `wr_strb` | Input | `DATA_WIDTH/8` | Active-high byte enables (bit `b` enables byte lane `b`) |

### 2.5 Host Read Data Stream Channel (Read FIFO → Host)
| Port | Direction | Width | Description |
| :--- | :---: | :---: | :--- |
| `rd_data_valid` | Output | 1 | Driven by registered `rd_out_valid_r` adapter (compensates for `sync_fifo` 1-cycle registered `rd_data` latency) |
| `rd_data_ready` | Input | 1 | Host is ready to consume the current read word (holds data when `0`) |
| `rd_data` | Output | `DATA_WIDTH` | Read payload word from `u_rd_fifo` |

### 2.6 Transaction Status, Progress, Debug, and Error Signals
| Port | Direction | Width | Description |
| :--- | :---: | :---: | :--- |
| `busy` | Output | 1 | High while either `u_burst` or `u_fsm` is active (`burst_busy \|\| fsm_busy`) |
| `burst_done` | Output | 1 | 1-cycle pulse when a burst finishes cleanly |
| `burst_error` | Output | 1 | 1-cycle pulse on command validation or FSM error |
| `error_code` | Output | 3 | Error code (defined in `FSM_and_Error_Handling_Spec.md`) |
| `curr_addr` | Output | `ADDR_WIDTH` | Current beat word address inside `u_burst` |
| `beats_remaining` | Output | `BURST_LEN_W+1` | Beats remaining in the active burst |
| `beats_completed` | Output | `BURST_LEN_W+1` | Beats completed in the active/last burst |
| `last_beat` | Output | 1 | High when issuing/completing the final beat of the burst |
| `fsm_state` | Output | 3 | Current Stage 4 `u_fsm` state (debug/verification visibility) |
| `burst_state` | Output | 3 | Current Stage 5 `u_burst` state (debug/verification visibility) |

### 2.7 FIFO Status & Error Flags
| Port | Direction | Width | Description |
| :--- | :---: | :---: | :--- |
| `wr_fifo_full` | Output | 1 | Write FIFO full flag |
| `wr_fifo_empty` | Output | 1 | Write FIFO empty flag |
| `wr_fifo_almost_full` | Output | 1 | Write FIFO almost-full flag |
| `wr_fifo_almost_empty` | Output | 1 | Write FIFO almost-empty flag |
| `wr_fifo_overflow` | Output | 1 | Write FIFO overflow pulse |
| `wr_fifo_underflow` | Output | 1 | Write FIFO underflow pulse |
| `rd_fifo_full` | Output | 1 | Read FIFO full flag |
| `rd_fifo_empty` | Output | 1 | Read FIFO empty flag |
| `rd_fifo_almost_full` | Output | 1 | Read FIFO almost-full flag |
| `rd_fifo_almost_empty` | Output | 1 | Read FIFO almost-empty flag |
| `rd_fifo_overflow` | Output | 1 | Read FIFO overflow pulse |
| `rd_fifo_underflow` | Output | 1 | Read FIFO underflow pulse |

### 2.8 External SRAM Bus Interface (Controller ↔ `sram_model`)
| Port | Direction | Width | Description |
| :--- | :---: | :---: | :--- |
| `sram_cs` | Output | 1 | Active-high chip select |
| `sram_we` | Output | 1 | Active-high write enable (mutually exclusive with `sram_re`) |
| `sram_re` | Output | 1 | Active-high read enable (mutually exclusive with `sram_we`) |
| `sram_addr` | Output | `ADDR_WIDTH` | Word address to SRAM |
| `sram_wdata` | Output | `DATA_WIDTH` | Write data word to SRAM |
| `sram_be` | Output | `DATA_WIDTH/8` | Active-high byte enables to SRAM |
| `sram_rdata` | Input | `DATA_WIDTH` | Read data returning from SRAM |
| `sram_rvalid` | Input | 1 | Read data valid indicator (from `sram_model` latency pipeline) |
| `sram_addr_err` | Input | 1 | Address/conflict error indicator from `sram_model` |

### 2.9 Recovery Semantics (`rst` vs. Auto-Recovery)
- **Pre-beat validation errors** (`ERR_ADDR_OOR`, `ERR_BURST_BOUNDARY`, `ERR_BURST_LEN`): rejected before beat 0; `burst_error` pulses for 1 cycle and the controller auto-recovers to `cmd_ready = 1`.
- **Mid-burst read abort:** Because `sync_fifo` has no separate flush port, asserting active-high synchronous `rst` cleanly flushes `u_rd_fifo`, `u_wr_fifo`, `rd_out_valid_r`, `u_burst`, and `u_fsm` while preserving committed data inside external `sram_model`.

---

## 3. Submodule Interfaces (Stages 2–5)

### 3.1 `sram_model` (Stage 2 — `rtl/memory/sram_model.v`)
- Parameters: `DATA_WIDTH=32`, `ADDR_WIDTH=8`, `MEM_DEPTH=256`, `READ_LATENCY=1`, `INIT_FILE=""`, `INIT_ZERO=1`
- Inputs: `clk`, `rst` (sync active-high; resets output/pipeline registers only, preserves array), `cs`, `we`, `re`, `addr[ADDR_WIDTH-1:0]`, `wdata[DATA_WIDTH-1:0]`, `be[BYTE_EN_W-1:0]`
- Outputs: `rdata[DATA_WIDTH-1:0]`, `rvalid`, `addr_err`
- Behavior:
  - **Synchronous write:** on `posedge clk`, if `cs && we && !re` and `addr < SRAM_DEPTH`, each byte lane `b` updates iff `be[b] == 1'b1`.
  - **Synchronous read with `READ_LATENCY`:** on `posedge clk`, if `cs && re && !we` and `addr < SRAM_DEPTH`, the word is sampled and delayed through a `READ_LATENCY`-stage output pipeline before appearing on `rdata` with `rvalid = 1`.
  - **Conflict/invalid:** if `we && re` or `addr >= SRAM_DEPTH`, sets `addr_err = 1`, performs no write, and outputs `0`.

### 3.2 `sync_fifo` (Stage 3 — `rtl/fifo/sync_fifo.v`)
- Parameters: `DATA_WIDTH=32`, `FIFO_DEPTH=16` (power of 2 `>= 2`), `ALMOST_FULL_THRESHOLD=FIFO_DEPTH-2`, `ALMOST_EMPTY_THRESHOLD=2`
- Inputs: `clk`, `rst` (sync active-high; does not clear `mem[]`), `wr_en`, `wr_data[DATA_WIDTH-1:0]`, `rd_en`
- Outputs: `rd_data[DATA_WIDTH-1:0]` (synchronous registered, 1-cycle latency), `full`, `empty`, `almost_full`, `almost_empty`, `overflow`, `underflow`, `occupancy[PTR_WIDTH:0]`
- Simultaneous R/W policy:
  - Partially full (`!full && !empty`): both execute; `occupancy` unchanged; `overflow=0`, `underflow=0`.
  - Empty: write executes; read rejected with `underflow=1` (no bypass).
  - Full: read executes; write rejected with `overflow=1` (no overwrite).
- Integration preparation (Stages 4–6):
  - **Write-data path:** `u_wr_fifo` packs `{wr_strb, wr_data}` (`DATA_WIDTH + BYTE_EN_W` bits) so byte enables stay aligned with data words.
  - **Read-data path (`rvalid` safety):** Because `sram_model` returns read data after `READ_LATENCY` cycles via `rvalid`, the controller FSM must reserve space before issuing SRAM reads (single-in-flight with `!rd_fifo_full`, or `rd_fifo_occupancy + in_flight_reads < FIFO_DEPTH`) so valid SRAM responses are never dropped.
  - **Host read handshake:** Because `rd_data` is synchronous registered (1-cycle latency), Stage 6 will pair `rd_en` with a registered valid flag so `rd_data_valid`/`rd_data_ready` remains cycle-exact.

### 3.2b `sram_controller_fsm` (Stage 4 — `rtl/control/sram_controller_fsm.v`)
- Parameters: `DATA_WIDTH=32`, `ADDR_WIDTH=8`, `MEM_DEPTH=256`, `READ_LATENCY=1`, `ARB_MODE=0` (`0`=RR, `1`=RD-prio, `2`=WR-prio)
- Handshakes: `wr_req_valid`/`wr_req_ready`/`wr_req_addr`, `rd_req_valid`/`rd_req_ready`/`rd_req_addr`
- Write FIFO interface: `wr_fifo_rd_en`, `wr_fifo_rd_data[{strb,wdata}]`, `wr_fifo_empty` (pops in `ST_DECODE`/`ST_WR_WAIT_DATA` so synchronous `rd_data` is ready in `ST_WR_ISSUE`)
- Read FIFO interface: `rd_fifo_wr_en`, `rd_fifo_wr_data`, `rd_fifo_full` (single-beat-in-flight reservation: checks `!rd_fifo_full` before issuing `sram_re`)
- SRAM interface: `sram_cs`, `sram_we`, `sram_re`, `sram_addr`, `sram_wdata`, `sram_be`, `sram_rdata`, `sram_rvalid`, `sram_addr_err`
- Status/debug: `busy`, `cmd_done`, `active_is_write`, `error_valid`, `error_code[2:0]`, `fsm_state[2:0]`

### 3.3 `burst_engine` (Stage 5 — `rtl/core/burst_engine.v`)
- Parameters: `DATA_WIDTH=32`, `ADDR_WIDTH=8`, `MEM_DEPTH=256`, `MAX_BURST_LEN=16`, `BURST_LEN_W=4` (`beats = cmd_len + 1`)
- Host burst command channel: `cmd_valid`, `cmd_ready`, `cmd_is_write` (`1`=write, `0`=read), `cmd_addr[ADDR_WIDTH-1:0]`, `cmd_len[BURST_LEN_W-1:0]`
- Write-data beat passthrough: `wr_data_valid`, `wr_data_ready` (`!wr_fifo_full`), `wr_data`, `wr_strb` → `wr_fifo_wr_en`, `wr_fifo_wr_data[{wr_strb, wr_data}]`, `wr_fifo_full`
- Stage 4 FSM interface: `fsm_wr_req_valid`/`fsm_wr_req_ready`/`fsm_wr_req_addr`, `fsm_rd_req_valid`/`fsm_rd_req_ready`/`fsm_rd_req_addr`, `fsm_cmd_done`, `fsm_error_valid`, `fsm_error_code[2:0]`
- Status/progress outputs: `busy`, `burst_done`, `burst_error`, `error_code[2:0]`, `curr_addr`, `beats_remaining`, `beats_completed`, `last_beat`, `burst_state[2:0]`
- Validation (atomic before beat 0 using overflow-safe wide arithmetic): checks `req_beats <= MAX_BURST_LEN` (`ERR_BURST_LEN`), `base_addr < MEM_DEPTH` (`ERR_ADDR_OOR`), and `base_addr + req_beats <= MEM_DEPTH` (`ERR_BURST_BOUNDARY`).
- AXI-safe `VALID`: `fsm_wr_req_valid` and `fsm_rd_req_valid` are purely state-driven continuous assignments (zero combinational dependence on `fsm_*_req_ready`).

---

## 4. Handshake and Transaction Protocols

1. **Transfer rule:** Every `valid`/`ready` channel transfers one item on `posedge clk` **if and only if** `valid == 1'b1 && ready == 1'b1`.
2. **Stability rule:** Once a producer asserts `valid`, it must keep payload signals (`addr`, `len`, `data`, `strb`) stable until `ready` is observed high.
3. **Byte-enable convention:** Little-endian lane mapping:
   - `strb[0]` → `data[7:0]`
   - `strb[1]` → `data[15:8]`
   - `strb[2]` → `data[23:16]`
   - `strb[3]` → `data[31:24]`
   - `strb == 0` is permitted on a beat (acts as a masked no-op write while still advancing the burst beat counter).
4. **Backpressure:**
   - Write backpressure: when `wr_fifo_full == 1`, `wr_data_ready = 0`.
   - Read backpressure: when `rd_fifo_full == 1`, FSM pauses issuing SRAM reads until the host drains at least one word.
5. **Partial final bursts:** Every length from `1` beat (`len = 0`) to `MAX_BURST_LEN` beats (`len = MAX_BURST_LEN - 1`) is directly supported, and `wr_strb` enables partial-word masking on any beat (including the final beat).

---

## 5. Multi-Configuration Verification Matrix (Target for Stages 6–8)

| Config ID | `DATA_WIDTH` | `ADDR_WIDTH` / `SRAM_DEPTH` | `FIFO_DEPTH` | `READ_LATENCY` | `MAX_BURST_LEN` | `ARB_MODE` |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| `CFG_DEFAULT` | `32` | `8` / `256` | `16` | `1` | `16` | `0` (Round-Robin) |
| `CFG_SMALL_LAT2` | `16` | `6` / `64` | `8` | `2` | `8` | `1` (Read-Priority) |
| `CFG_WIDE_LAT3` | `64` | `7` / `128` | `8` | `3` | `16` | `2` (Write-Priority) |
