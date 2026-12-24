# Advanced Parameterized SRAM Controller — Engineering Report

**Project Title:** Advanced Parameterized SRAM Controller with FIFO Buffering, Burst Transactions, Arbitration, and Advanced Functional Verification  
**Project Root:** `D:\xilix\Advanced_SRAM_Controller`  
**HDL Standard:** Synthesizable Verilog-2001 (RTL); `-g2012` testbenches  
**Verification Toolchain:** Icarus Verilog `12.0 (devel)`, `vvp`, GTKWave, PowerShell 5.1, Python `3.13.15`, Git `2.55.0.windows.4`  
**Platform:** Microsoft Windows 11 (`10.0.26300.0`)  
**Report Basis:** Stages 1–8 verified implementation and simulation data (2026-12-24)

> **Scope Statement:** All verification results and performance metrics in this report originate from RTL simulation in Icarus Verilog 12.0. No formal verification, formal coverage closure, ASIC synthesis, physical design, timing closure, FPGA implementation, or silicon validation is claimed.

---

## 2. Abstract

This report documents the design, modular RTL implementation, functional verification, automated regression framework, and simulated performance analysis of a parameterized single-port synchronous SRAM controller. Developed across eight completed engineering stages, the controller integrates a burst transaction engine (`burst_engine`), independent synchronous write and read FIFOs (`sync_fifo`), a configurable 8-state request arbiter and protocol FSM (`sram_controller_fsm`), and a 1-bit AXI-Stream-compatible read-data adapter (`rd_out_valid_r`) inside `sram_controller_top`, while keeping the synchronous SRAM model (`sram_model`) strictly external. The complete master regression (`scripts/run_full_regression.ps1`) executes **7,165 self-checking checks** across Stages 2–7 and the Stage 8 performance benchmark suite with **7,165 passed, 0 failed, 0 assertion failures, 0 compiler warnings, and 0 skipped stages** across two consecutive runs (`13.502 s` and `12.719 s`).

---

## 3. Introduction

Modern SoC subsystems rarely expose raw SRAM timing pins directly to masters such as CPUs or DMA engines. Synchronous SRAM devices impose strict address/enable timing, multi-cycle read latency pipelines, byte-lane write masking, and single-port read/write mutual exclusion. A dedicated SRAM controller abstracts those constraints behind standardized `valid`/`ready` handshake channels, FIFO buffering, burst addressing, arbitration, and deterministic error detection.

## 4. Problem Statement

Directly coupling a host master to a single-port SRAM introduces five practical engineering challenges:
1. **Timing coupling & backpressure:** Hosts may produce write beats irregularly or stall read consumption while SRAM read responses return after a fixed `READ_LATENCY`.
2. **Burst overhead:** Issuing separate per-word commands wastes host interface bandwidth and risks address wraparound near memory boundaries.
3. **Byte-level updates:** Partial-word writes must preserve unaffected bytes while keeping byte enables strictly aligned with their matching data word.
4. **Protocol hazards:** Simultaneous `we && re`, out-of-range addresses, and missing `rvalid` responses can silently corrupt memory or deadlock the bus.
5. **Reusability:** Hard-coding data width, depth, latency, or FIFO depth forces redesign across target macros.

## 5. Project Objectives

- Design clean, modular, **synthesizable Verilog-2001** RTL strictly separated from simulation-only code.
- Parameterize `DATA_WIDTH`, `ADDR_WIDTH`, `MEM_DEPTH`, `READ_LATENCY`, `FIFO_DEPTH`, `MAX_BURST_LEN`, `BURST_LEN_W`, and `ARB_MODE`.
- Support non-power-of-two memory depths without address truncation or silent aliasing.
- Verify every module and the integrated top level using independent golden reference models, reproducible random seeds, procedural protocol assertions, and software coverage counters.
- Automate full regression execution and measure actual simulated latency, throughput, and backpressure impact across multiple configurations.

## 6. Design Requirements

- Single synchronous clock domain (`clk`, rising-edge triggered) with active-high synchronous reset (`rst`).
- Valid/ready handshake channels for burst commands, write data streams, and read data streams.
- Support bursts of `1` to `MAX_BURST_LEN` beats using `beats = cmd_len + 1`.
- Little-endian active-high byte-enable strobes (`wr_strb[b]` enables byte lane `[b*8 +: 8]`).
- Atomic pre-beat range/length validation preventing partial out-of-range writes.
- Three arbitration policies (`ARB_MODE`: `0`=Round-Robin, `1`=Read-Priority, `2`=Write-Priority).
- External SRAM interface decoupled from `sram_controller_top` for drop-in use with real BRAM or ASIC SRAM macros.

---

## 7. System Architecture

![Integrated RTL Hierarchy](../images/architecture_overview.svg)

Complete Mermaid source diagrams for the system block diagram, internal connections, write/read data paths, FSM state machines, burst sequence, recovery flow, and text timing waveforms are maintained in [Diagrams_and_Timing.md](architecture/Diagrams_and_Timing.md).

### Architectural Separation
| Layer | File | Stage | Synthesizable? |
| :--- | :--- | :---: | :---: |
| External Memory Model | `rtl/memory/sram_model.v` | 2 | Operational logic yes; `INIT_ZERO`/`INIT_FILE` isolated under `` `ifndef SYNTHESIS `` |
| Synchronous FIFO | `rtl/fifo/sync_fifo.v` | 3 | Yes (Verilog-2001); parameter checks isolated under `` `ifndef SYNTHESIS `` |
| Controller FSM & Arbiter | `rtl/control/sram_controller_fsm.v` | 4 | Yes (Verilog-2001); parameter checks isolated under `` `ifndef SYNTHESIS `` |
| Burst Transaction Engine | `rtl/core/burst_engine.v` | 5 | Yes (Verilog-2001); parameter checks isolated under `` `ifndef SYNTHESIS `` |
| Controller Top | `rtl/core/sram_controller_top.v` | 6 | Yes (Verilog-2001) |

## 8. Block-Level Architecture

`sram_controller_top` connects four submodules inside one synchronous domain while exposing the SRAM pins externally:
- **`u_burst`** (`burst_engine`): Accepts host burst commands, validates length/address/boundary atomically, packs `{wr_strb, wr_data}` into `u_wr_fifo`, and steps through `beats = cmd_len + 1` single-beat FSM requests.
- **`u_wr_fifo`** (`sync_fifo`, width `DATA_WIDTH + DATA_WIDTH/8`): Buffers write beats with their byte enables so lane masks never misalign.
- **`u_rd_fifo`** (`sync_fifo`, width `DATA_WIDTH`): Buffers returning `sram_rdata` words.
- **`u_fsm`** (`sram_controller_fsm`): Arbitrates requests, pops `u_wr_fifo` one cycle ahead of `ST_WR_ISSUE`, checks `!rd_fifo_full` before asserting `sram_re`, guards `READ_LATENCY` with a timeout counter, and drives `sram_*`.
- **`rd_out_valid_r` adapter:** Adapts `u_rd_fifo`'s synchronous 1-cycle registered `rd_data` into a bubble-free AXI-Stream-like `rd_data_valid`/`rd_data_ready` channel.

## 9. Module Descriptions

### 10. Parameterization Strategy
| Parameter | Default | Verified Values | Constraints / Notes |
| :--- | :---: | :---: | :--- |
| `DATA_WIDTH` | `32` | `16`, `32`, `64` | Positive multiple of 8 (`BYTE_EN_W = DATA_WIDTH / 8`) |
| `ADDR_WIDTH` | `8` | `6`, `7`, `8` | Word-address width (`MEM_DEPTH <= 2^ADDR_WIDTH`) |
| `MEM_DEPTH` | `256` | `48`, `128`, `256` | Power-of-two and non-power-of-two supported |
| `READ_LATENCY` | `1` | `1`, `2`, `3` | Cycles from `sram_re` edge to valid `sram_rdata` (`>= 1`) |
| `FIFO_DEPTH` | `16` | `4`, `8`, `16`, `32` | Power of 2 `>= 2` |
| `ALMOST_FULL_THRESHOLD` | `FIFO_DEPTH - 2` | `2`, `3`, `6`, `14`, `28` | `1 <= AF < FIFO_DEPTH` |
| `ALMOST_EMPTY_THRESHOLD` | `2` | `1`, `2`, `4` | `1 <= AE <= AF` |
| `MAX_BURST_LEN` | `16` | `16` | Maximum beats allowed per burst |
| `BURST_LEN_W` | `4` | `4`, `5` | `beats = cmd_len + 1`; width `5` used in TBs to test `ERR_BURST_LEN` |
| `ARB_MODE` | `0` | `0`, `1`, `2` | `0`=Round-Robin, `1`=Read-Priority, `2`=Write-Priority |

### 11. SRAM Memory Model (`rtl/memory/sram_model.v`)
Single-port synchronous SRAM supporting byte-enabled writes (`mem[addr][b*8 +: 8] <= wdata[b*8 +: 8]`), configurable `READ_LATENCY` output pipeline (`generate` block for `L == 1` vs. `L >= 2`), zero-extended non-power-of-two range check (`{1'b0, addr} < MEM_DEPTH_U`), and mutual-exclusion check (`we && re` asserts `addr_err = 1` with no write or read). Active-high synchronous `rst` clears only pipeline/output registers (`rdata`, `rvalid`, `addr_err`) and preserves `mem[]`.

### 12. FIFO Architecture (`rtl/fifo/sync_fifo.v`)
Synchronous circular-buffer FIFO using `PTR_WIDTH`-bit wrap pointers (`FIFO_DEPTH` power of 2) and an exact `(PTR_WIDTH+1)`-bit `occupancy` counter. Features **synchronous registered `rd_data` (1-cycle read latency)**, combinational `full`/`empty`/`almost_full`/`almost_empty`, and 1-cycle registered `overflow`/`underflow` pulses. Simultaneous R/W behavior:
- **Partially full (`!full && !empty`):** Both execute; `occupancy` unchanged; `overflow = 0`, `underflow = 0`.
- **Empty (`empty == 1`):** Write executes (`0 -> 1`); read rejected with `underflow = 1` (no bypass).
- **Full (`full == 1`):** Read executes (`DEPTH -> DEPTH-1`); write rejected with `overflow = 1` (no overwrite).

### 13. Controller FSM and Arbitration (`rtl/control/sram_controller_fsm.v`)
Implements the 8-state encoding: `ST_IDLE (000)`, `ST_DECODE (001)`, `ST_WR_WAIT_DATA (010)`, `ST_WR_ISSUE (011)`, `ST_RD_ISSUE (100)`, `ST_RD_WAIT_LAT (101)`, `ST_DONE (110)`, and `ST_ERROR (111)`.
- **Arbitration:** On simultaneous `wr_req_valid && rd_req_valid` in `ST_IDLE`, `ARB_MODE=0` alternates using `last_grant_is_wr` (initialized to `1` on reset so first tie grants READ deterministically), `ARB_MODE=1` favors READ, and `ARB_MODE=2` favors WRITE.
- **Safety:** Pops `u_wr_fifo` in `ST_DECODE`/`ST_WR_WAIT_DATA` so data is ready on `ST_WR_ISSUE`. Checks `!rd_fifo_full` before issuing `sram_re` (single-beat-in-flight). `lat_cnt` timeout guard raises `ERR_PROTOCOL (3'b110)` if `sram_rvalid` fails to arrive or `sram_addr_err` asserts. Illegal states safely recover to `ST_IDLE`.

### 14. Burst Transaction Engine (`rtl/core/burst_engine.v`)
Six-state coordinator (`BST_IDLE`, `BST_VALIDATE`, `BST_ISSUE`, `BST_WAIT_DONE`, `BST_DONE`, `BST_ERROR`) sitting in front of the single-beat Stage 4 FSM.
- Performs atomic overflow-safe wide arithmetic (`CALC_W = max(ADDR_WIDTH, BURST_LEN_W+1) + 1`):
  - `len_err`: `beats_ext > MAX_BURST_LEN_EXT` → `ERR_BURST_LEN (3'b011)`
  - `addr_err`: `addr_ext >= MEM_DEPTH_EXT` → `ERR_ADDR_OOR (3'b001)`
  - `bnd_err`: `addr_ext + beats_ext > MEM_DEPTH_EXT` → `ERR_BURST_BOUNDARY (3'b010)`
- Drives `fsm_wr_req_valid` and `fsm_rd_req_valid` strictly from state registers (zero combinational dependence on `fsm_*_req_ready`), avoiding delta-cycle oscillation and deadlocks.

### 15. Top-Level Integration (`rtl/core/sram_controller_top.v`)
Unified host interface with exact `valid`/`ready` semantics across command, write-data, and read-data channels. The 1-bit `rd_out_valid_r` adapter drives:
```verilog
assign rd_fifo_rd_en = !rd_fifo_empty && (!rd_out_valid_r || rd_data_ready);
```
Because `rd_out_valid_r` holds beat 0 while `u_rd_fifo` buffers up to `FIFO_DEPTH` additional beats, effective read buffering is **`FIFO_DEPTH + 1` words**. Full port definitions appear in [Interface_and_Parameter_Spec.md](specifications/Interface_and_Parameter_Spec.md).

---

## 16. Read and Write Operation Sequences

- **Write Burst:** Host asserts `cmd_valid` (`cmd_is_write=1`, `cmd_addr`, `cmd_len`) and may simultaneously stream beat 0 on `wr_data_valid`. `u_burst` validates the full burst in `BST_VALIDATE`, then sequences `beats = cmd_len + 1` single-beat writes through `u_fsm`. Each beat completes in 4 cycles steady-state when write data is available.
- **Read Burst:** Host asserts `cmd_valid` (`cmd_is_write=0`, `cmd_addr`, `cmd_len`). `u_burst` validates range atomically and issues each read sequentially through `u_fsm`, pausing in `ST_RD_ISSUE` whenever `rd_fifo_full == 1`. After `READ_LATENCY` cycles, `sram_rvalid` pushes `sram_rdata` into `u_rd_fifo`, and `rd_out_valid_r` presents words sequentially to the host while holding data stably during `rd_data_ready == 0`.

## 17. Error Detection and Recovery

| Code | Name | Trigger | Behavior |
| :---: | :--- | :--- | :--- |
| `3'b000` | `ERR_NONE` | Normal operation | — |
| `3'b001` | `ERR_ADDR_OOR` | `cmd_addr >= MEM_DEPTH` | Rejected pre-beat; 0 SRAM accesses; auto-recovers |
| `3'b010` | `ERR_BURST_BOUNDARY` | `cmd_addr + (cmd_len + 1) > MEM_DEPTH` | Rejected pre-beat; 0 SRAM accesses; auto-recovers |
| `3'b011` | `ERR_BURST_LEN` | `(cmd_len + 1) > MAX_BURST_LEN` | Rejected pre-beat; 0 SRAM accesses; auto-recovers |
| `3'b100` | `ERR_FIFO_OVERFLOW` | Reserved/FIFO fault code | `sync_fifo` exposes `overflow` directly |
| `3'b101` | `ERR_FIFO_UNDERFLOW` | Reserved/FIFO fault code | `sync_fifo` exposes `underflow` directly |
| `3'b110` | `ERR_PROTOCOL` | `sram_addr_err` or `READ_LATENCY` timeout | Halts remaining beats; pulses `burst_error`; sync `rst` clears unread read data |

## 18. Reset Behavior

Active-high synchronous `rst` resets `u_burst`, `u_fsm`, `u_wr_fifo` pointers/occupancy/flags, `u_rd_fifo` pointers/occupancy/flags, `rd_out_valid_r`, and `sram_model` output/pipeline registers. **Committed SRAM array contents (`sram_model.mem[]`) are preserved across controller resets**, matching physical SRAM hardware. Because `sync_fifo` has no separate flush port, asserting `rst` is the documented mechanism for clearing stale unread words after a mid-burst read abort.

---

## 19. Verification Methodology

Verification combines independent byte-array golden reference models, strict case-inequality comparisons (`!==`) to trap `X`/`Z` states, host-to-SRAM write-alignment queue monitoring, deterministic `$random` seeds, cycle-stamped procedural protocol assertions (Icarus Verilog 12.0 compatible), and explicit software functional coverage bins.

- **Simulation-based verification:** Executed with `iverilog -g2012 -Wall` and `vvp`.
- **Software functional coverage:** Explicit integer hit counters for states, burst lengths, address corners, byte strobes, FIFO flags, backpressure, resets, errors, recoveries, and sequences.
- **Not performed:** Formal verification (equivalence checking / model checking / SVA) and formal coverage closure were **not** performed.

## 20. Directed Verification Results

Across Stages 2–6 and Stage 7 Part A, directed suites verified:
- **Stage 2 (`sram_model_tb.v`):** 509/509 checks across 4 configs (`CFG_DEFAULT`, `CFG_SMALL_NONPOW2_LAT2`, `CFG_WIDE_LAT3`, `CFG_INIT_HEX`).
- **Stage 3 (`sync_fifo_tb.v`):** 682/682 checks across 3 configs (`CFG_DEFAULT`, `CFG_SMALL`, `CFG_WIDE`).
- **Stage 4 (`sram_controller_fsm_tb.v`):** 195/195 checks across 3 arbitration modes (`RR`, `RD-prio`, `WR-prio`) and latencies 1/2/3.
- **Stage 5 (`burst_engine_tb.v`):** 860/860 checks integrated with real Stages 2–4 across 3 configs.
- **Stage 6 (`sram_controller_top_tb.v`):** 501/501 checks on integrated `sram_controller_top` + external `sram_model`.
- **Stage 7 Directed (D1–D20 + D13b):** Single/multi-beat bursts (1, 2, 4, 8, 16), back-to-back & alternating R/W, partial bytes & zero-strobe no-op, all-0/all-1/walking-1/walking-0, address/length/boundary errors, read/write FIFO backpressure (hitting `rd_fifo_full` and `wr_fifo_full`), delayed beat-0 write (`ST_WR_WAIT_DATA`), mid-burst WR/RD reset investigation, injected `ERR_PROTOCOL` abort, consecutive commands, and simultaneous `cmd_valid` + beat 0.

## 21. Constrained-Random Verification Results

Stage 7 Part B executed **120 constrained-random transactions per configuration** (360 total randomized bursts/events) using fixed reproducible seeds:
- `CFG_DEFAULT_32B_256_LAT1` (seed `0x5A170001`): **1,547 / 1,547 PASS**, `0 AssertFail`, `0` warnings.
- `CFG_SMALL_16B_48_LAT2` (seed `0x5A170002`): **1,228 / 1,228 PASS**, `0 AssertFail`, `0` warnings.
- `CFG_WIDE_64B_128_LAT3` (seed `0x5A170003`): **1,478 / 1,478 PASS**, `0 AssertFail`, `0` warnings.

Every run ended with a full-memory sweep (`verify_region(0, MEM_DEPTH)`) matching the independent golden reference model byte-for-byte.

## 22. Functional Coverage Counters and Limitations

| Coverage Metric | `DEFAULT (32b/256/LAT=1)` | `SMALL (16b/48/LAT=2)` | `WIDE (64b/128/LAT=3)` |
| :--- | :---: | :---: | :---: |
| Applicable Software Bins Hit | **34/34 (100.0%)** | **34/34 (100.0%)** | **34/34 (100.0%)** |
| FSM States Visited (`0xFF` = 8/8) | `0xFF` | `0xFF` | `0xFF` |
| Burst States Visited (`0x3F` = 6/6) | `0x3F` | `0x3F` | `0x3F` |
| Transactions (WR / RD) | 73 / 94 | 61 / 80 | 75 / 83 |
| SRAM Beats (WR / RD) | 611 / 860 | 495 / 597 | 687 / 794 |
| FIFO Full Hits (`WRF` / `RDF`) | 267 / 34 | 693 / 25 | 353 / 32 |
| Backpressure (`RD_BP` / `WR_BP` / `RD_HOLD`) | 407 / 250 / 404 | 445 / 680 / 441 | 390 / 334 / 388 |
| Active Resets (`ACT_WR` / `ACT_RD`) | 3 / 2 | 2 / 5 | 4 / 2 |
| Errors (`OOR` / `BND` / `LEN` / `PROTO`) | 0* / 10 / 3 / 1 | 4 / 8 / 6 / 1 | 0* / 9 / 7 / 1 |

*\*Structurally unreachable bins honestly excluded per config: `ERR_ADDR_OOR` when `MEM_DEPTH == 2^ADDR_WIDTH` (depths 256 and 128), and `MIXED` byte strobe on 16-bit (2-byte) words.*

### Reset & Error-Recovery Investigation Findings
- **D15 (Mid-burst write reset):** On all 3 configs, exactly **3 / 12** beats committed on `sram_we` prior to `rst` survived in `sram_model`; the remaining 9 uncommitted/queued beats were aborted cleanly.
- **D16 (Mid-burst read reset):** Both `rd_out_valid_r` (beat 0) and `u_rd_fifo` (beat 1+) held unread data before `rst`; synchronous `rst` cleared both (`rd_data_valid = 0`, `rd_fifo_empty = 1`) with zero stale data leaking afterward while committed SRAM survived.
- **D17 (Mid-burst `ERR_PROTOCOL`):** Injected `sram_addr_err` halted the read burst cleanly at beat 1 with `error_code = 3'b110` and auto-recovered `cmd_ready = 1`; beat 0 remained held in `rd_out_valid_r` until cleared by synchronous `rst`.

---

## 23. Automated Regression Methodology

![Master Regression Summary](../images/regression_summary_chart.svg)

`scripts/run_full_regression.ps1` orchestrates all Stage 2–7 scripts plus `scripts/run_performance_analysis.ps1`, writes dedicated per-stage console logs (`reports/regression/full_run_*.log`) without overwriting stage reports, halts on failure (returning nonzero exit code `1`), validates JSON structures, and emits `full_regression_report.txt` and `full_regression_summary.json`.

| Stage | Suite | Exit | Checks | Passed | Failed | AssertFail | Warn | Run 2 Duration |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `Stage2` | Parameterized SRAM Model | 0 | 509 | 509 | 0 | 0 | 0 | 1.783 s |
| `Stage3` | Synchronous FIFO Architecture | 0 | 682 | 682 | 0 | 0 | 0 | 1.423 s |
| `Stage4` | Controller FSM & Arbitration | 0 | 195 | 195 | 0 | 0 | 0 | 1.440 s |
| `Stage5` | Burst Transaction Engine | 0 | 860 | 860 | 0 | 0 | 0 | 1.677 s |
| `Stage6` | Complete RTL Integration | 0 | 501 | 501 | 0 | 0 | 0 | 1.539 s |
| `Stage7` | Advanced Functional Verification | 0 | 4,253 | 4,253 | 0 | 0 | 0 | 2.989 s |
| `Stage8Perf` | Performance Benchmark Suite | 0 | 165 | 165 | 0 | 0 | 0 | 1.601 s |
| **Grand Total** | **All Stages (0 skipped)** | **0** | **7,165** | **7,165** | **0** | **0** | **0** | **12.719 s** |

All 8 JSON report files under `reports/` validated cleanly using Python `json.load(..., encoding='utf-8-sig')`.

---

## 24. Performance Analysis

All metrics come directly from `reports/performance/performance_summary.json` (measured in `sram_controller_perf_tb.v`, NOT derived from theoretical formulas):
- **`t_start`:** rising clock edge of `cmd_valid && cmd_ready`.
- **`t_end`:** rising edge of `burst_done` (writes) or later of final `rd_data_valid && rd_data_ready` and `!busy` (reads).

![Simulated Burst Latency Scaling](../images/burst_latency_scaling.svg)

![Effective Byte Throughput Comparison](../images/throughput_bytes_per_cycle.svg)

### `CFG_DEFAULT_32B_256_LAT1` (32b, depth 256, `LAT=1`, `FIFO=8`, `ARB=0`)
| Scenario | Beats | Cycles | Cyc/Beat | Beats/Cyc | Bytes/Cyc | Idle | Stall |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `WR_1` | 1 | 6 | 6.00 | 0.167 | 0.67 | 5 | 0 |
| `RD_1` | 1 | 8 | 8.00 | 0.125 | 0.50 | 6 | 0 |
| `WR_4` | 4 | 18 | 4.50 | 0.222 | 0.89 | 14 | 0 |
| `WR_8` | 8 | 34 | 4.25 | 0.235 | 0.94 | 26 | 0 |
| `WR_16` | 16 | 66 | 4.12 | 0.242 | 0.97 | 50 | 0 |
| `RD_4` | 4 | 23 | 5.75 | 0.174 | 0.70 | 15 | 0 |
| `RD_8` | 8 | 43 | 5.38 | 0.186 | 0.74 | 27 | 0 |
| `RD_16` | 16 | 83 | 5.19 | 0.193 | 0.77 | 51 | 0 |
| `RD_16_BP` | 16 | 86 | 5.38 | 0.186 | 0.74 | 37 | 24 |
| `WR_16_BP` | 16 | 94 | 5.88 | 0.170 | 0.68 | 78 | 14 |

### `CFG_SMALL_16B_48_LAT2` (16b, depth 48, `LAT=2`, `FIFO=4`, `ARB=1`)
| Scenario | Beats | Cycles | Cyc/Beat | Beats/Cyc | Bytes/Cyc | Idle | Stall |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `WR_1` | 1 | 6 | 6.00 | 0.167 | 0.33 | 5 | 0 |
| `RD_1` | 1 | 9 | 9.00 | 0.111 | 0.22 | 7 | 0 |
| `WR_4` | 4 | 18 | 4.50 | 0.222 | 0.44 | 14 | 0 |
| `WR_8` | 8 | 34 | 4.25 | 0.235 | 0.47 | 26 | 0 |
| `WR_16` | 16 | 66 | 4.12 | 0.242 | 0.48 | 50 | 0 |
| `RD_4` | 4 | 27 | 6.75 | 0.148 | 0.30 | 19 | 0 |
| `RD_8` | 8 | 51 | 6.38 | 0.157 | 0.31 | 35 | 0 |
| `RD_16` | 16 | 99 | 6.19 | 0.162 | 0.32 | 67 | 0 |
| `RD_16_BP` | 16 | 102 | 6.38 | 0.157 | 0.31 | 45 | 32 |
| `WR_16_BP` | 16 | 94 | 5.88 | 0.170 | 0.34 | 78 | 14 |

### `CFG_WIDE_64B_128_LAT3` (64b, depth 128, `LAT=3`, `FIFO=8`, `ARB=2`)
| Scenario | Beats | Cycles | Cyc/Beat | Beats/Cyc | Bytes/Cyc | Idle | Stall |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `WR_1` | 1 | 6 | 6.00 | 0.167 | 1.33 | 5 | 0 |
| `RD_1` | 1 | 10 | 10.00 | 0.100 | 0.80 | 8 | 0 |
| `WR_4` | 4 | 18 | 4.50 | 0.222 | 1.78 | 14 | 0 |
| `WR_8` | 8 | 34 | 4.25 | 0.235 | 1.88 | 26 | 0 |
| `WR_16` | 16 | 66 | 4.12 | 0.242 | 1.94 | 50 | 0 |
| `RD_4` | 4 | 31 | 7.75 | 0.129 | 1.03 | 23 | 0 |
| `RD_8` | 8 | 59 | 7.38 | 0.136 | 1.08 | 43 | 0 |
| `RD_16` | 16 | 115 | 7.19 | 0.139 | 1.11 | 83 | 0 |
| `RD_16_BP` | 16 | 118 | 7.38 | 0.136 | 1.08 | 69 | 24 |
| `WR_16_BP` | 16 | 94 | 5.88 | 0.170 | 1.36 | 78 | 14 |

## 25. Parameter Comparison

- **Single-beat FSM overhead:** Sequential scheduling between `u_burst` and `u_fsm` limits burst writes to `4 cycles/beat` steady-state (`WR_16 = 66 cyc`) and burst reads to `4 + READ_LATENCY cycles/beat` (`RD_16 = 83 / 99 / 115 cyc`).
- **`DATA_WIDTH`:** Beat throughput (`beats/cycle`) is identical across widths at the same latency (`WR_16 = 0.242` on 16b, 32b, and 64b). Byte throughput scales proportionally on writes (`0.48 → 0.97 → 1.94 B/cyc`), whereas on reads `LAT=3` partially offsets the 64-bit bus width (`1.11 B/cyc` vs. `0.77 B/cyc`, i.e., **1.44×** instead of 2.0×).
- **`FIFO_DEPTH` & backpressure:** `RD_16_BP` adds only `+3 cycles` in all three configs because the FSM cadence absorbs most 1-of-4 host stalls inside `u_rd_fifo` + `rd_out_valid_r`. However, `FIFO_DEPTH=4` recorded more backpressure stall cycles (`32`) than `FIFO_DEPTH=8` (`24`).

---

## 26. Limitations

- **Simulation-only verification:** Tested exclusively in Icarus Verilog 12.0; no synthesis, FPGA place-and-route, ASIC physical design, timing closure, or silicon testing has been performed.
- **No formal verification / SVA:** Icarus Verilog 12.0 lacks native SVA and `covergroup`; checks are procedural and software-counted.
- **Single-beat-in-flight throughput:** `u_fsm` does not pipeline multiple consecutive SRAM reads or writes within a burst (`4` to `7` cycles/beat steady-state).
- **No dedicated FIFO flush port:** Recovering from a mid-burst read abort requires active-high synchronous `rst`.
- **Single clock domain:** No asynchronous CDC FIFO support.
- **Waveform GUI inspection:** All VCD files exist and their headers were verified programmatically, but interactive GTKWave GUI screenshots were **not** captured.
- **UTF-8 BOM in JSON:** PowerShell 5.1 writes UTF-8 JSON with a BOM (`utf-8-sig`).

## 27. Future Improvements

1. Pipelined burst execution inside `u_fsm` (approaching `1 beat/cycle` peak throughput with an in-flight read-tag shift register).
2. Optional synchronous `flush` port on `sync_fifo` for software-triggered abort recovery without full controller reset.
3. Optional dual-clock asynchronous FIFO wrapper with Gray-code pointers for CDC host/SRAM domains.
4. Full-chip wrapper exposing AXI4-Lite or Wishbone CSR/data bus adapters.
5. Synthesis/linting in Yosys and formal assertion checking using SymbiYosys.
6. Saved GTKWave `.gtkw` layout presets and visual waveform captures.

## 28. Conclusion

The Advanced Parameterized SRAM Controller project successfully progressed through eight structured engineering stages — from architecture specification through parameterized RTL implementation, unit verification, top-level integration, directed and constrained-random advanced verification, automated regression orchestration, and simulated performance profiling. The final regression passes **7,165 / 7,165 checks** with **0 assertion failures**, **0 compiler warnings**, and **0 skipped stages**, establishing a clean, reproducible RTL and verification foundation ready for final Stage 10 audit and publication.

## 29. References

1. IEEE Std 1364-2001 — *IEEE Standard for Verilog Hardware Description Language*.
2. Icarus Verilog 12.0 Documentation — `iverilog` / `vvp` / GTKWave toolchain.
3. Project Specifications & Reports:
   - [System_Architecture.md](architecture/System_Architecture.md)
   - [Diagrams_and_Timing.md](architecture/Diagrams_and_Timing.md)
   - [Interface_and_Parameter_Spec.md](specifications/Interface_and_Parameter_Spec.md)
   - [FSM_and_Error_Handling_Spec.md](specifications/FSM_and_Error_Handling_Spec.md)
   - [Verification_Strategy.md](verification/Verification_Strategy.md)
   - [full_regression_summary.json](../reports/regression/full_regression_summary.json)
   - [performance_summary.json](../reports/performance/performance_summary.json)
