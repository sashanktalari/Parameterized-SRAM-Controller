# Verification Strategy — Advanced Parameterized SRAM Controller

## 1. Objectives

The verification environment must prove — with **zero fabricated metrics** and **reproducible seeds** — that every individual module and the integrated SRAM controller satisfy all functional, protocol, boundary, error-handling, and performance requirements in **Icarus Verilog 12.0**.

---

## 2. Layered Verification Plan

| Layer | Location | Scope | Planned Stage |
| :--- | :--- | :--- | :---: |
| Unit: SRAM Model | `testbench/unit/sram_model_tb.v` | Writes, reads, byte enables, `READ_LATENCY`, bounds, `we && re` conflict, `INIT_FILE` | Stage 2 |
| Unit: Sync FIFO | `testbench/unit/sync_fifo_tb.v` | Fill/drain, wraparound, full/empty/almost flags, simultaneous R/W, overflow/underflow | Stage 3 |
| Unit: Controller FSM | `testbench/unit/sram_controller_fsm_tb.v` | Every FSM state/transition, all 3 arbitration modes, error & recovery paths | Stage 4 |
| Unit: Burst Engine | `testbench/unit/burst_engine_tb.v` | Lengths `1..MAX_BURST_LEN`, address increment, boundary rejection, `last_beat` | Stage 5 |
| Integration | `testbench/integration/sram_controller_tb.v` | End-to-end controller + SRAM across 3 parameter configurations | Stage 6–7 |
| Random / Stress | `testbench/random/sram_random_tb.v` | Constrained-random R/W, bursts, backpressure, simultaneous requests, fixed seeds | Stage 7–8 |

---

## 3. Core Verification Components (Stage 7)

1. **Independent Reference Memory Model (Golden Scoreboard):**
   - Maintained in the testbench as an independent byte-addressable array `ref_mem`.
   - Updated **only** on accepted write beats using `wr_strb` byte masking.
   - Checked against every read beat returned on `rd_data` using strict case inequality (`!==`) so `X` or `Z` states always fail immediately.
2. **Protocol Checkers / Procedural Assertions (Icarus Verilog 12.0 Compatible):**
   - Note: Icarus Verilog 12.0 does not support full SystemVerilog concurrent Assertions (`assert property` / SVA). We will therefore write deterministic, clock-sampled **procedural assertions and protocol monitors** using `-g2012` (`if (...) begin $display("[ASSERT_FAIL] ..."); fail_count = fail_count + 1; end`).
   - Checked invariants:
     - `sram_we` and `sram_re` are never high simultaneously.
     - `wr_req_ready` and `rd_req_ready` are never high simultaneously.
     - `sram_addr < SRAM_DEPTH` whenever `sram_cs == 1`.
     - FIFO never corrupts occupancy (`0 <= count <= FIFO_DEPTH`).
     - No `X`/`Z` on control outputs or valid read data after reset.
     - `cmd_done` and `error_valid` are mutually exclusive for a single command.
     - Writes are never issued while in `ST_ERROR` or `ST_IDLE`.
3. **Functional Coverage Counters (Honest Software Counters):**
   - Because Icarus Verilog 12.0 lacks native `covergroup`/`coverpoint` reporting, the testbench maintains explicit integer coverage bins printed verbatim in the verification summary and saved to `reports/coverage/`:
     - All FSM states visited (`ST_IDLE` .. `ST_ERROR`).
     - All arbitration modes (`RR`, `RD-prio`, `WR-prio`) and simultaneous conflict ties.
     - Burst lengths (`1`, `2`, `4`, `8`, `MAX_BURST_LEN`).
     - All byte-enable patterns (`0000`, single-byte lanes, halfwords, full word, mixed).
     - FIFO corner states (`empty`, `almost_empty`, `almost_full`, `full`, simultaneous R/W, overflow attempt, underflow attempt).
     - Error codes (`ERR_ADDR_OOR`, `ERR_BURST_BOUNDARY`, `ERR_PROTOCOL`, recovery to valid transaction).
     - Address corners (`0`, `1`, `SRAM_DEPTH - 2`, `SRAM_DEPTH - 1`, `SRAM_DEPTH`).
4. **Reproducible Randomization:**
   - Every randomized test uses an explicit fixed `seed` printed in the log and saved in reports.
   - Any failure can be replayed identically by re-running with the same seed.

---

## 4. Regression & Performance Metrics (Stage 8)

- Automated Windows PowerShell / Python regression runner (`scripts/run_regression.ps1` and/or `scripts/run_regression.py`).
- Compiles and executes every testbench across `CFG_DEFAULT`, `CFG_SMALL_LAT2`, and `CFG_WIDE_LAT3`.
- Captures:
  - Compiler warnings and errors.
  - Pass / fail counts and exit codes (returns **nonzero exit code** on any failure!).
  - Machine-readable JSON report (`reports/regression/summary.json`) and human-readable Markdown/text summary.
  - Performance measurements (`reports/performance/`): single-read latency, single-write latency, burst read/write average throughput (beats/cycle and MB/s at a nominal documented clock frequency), and FIFO utilization.
  - VCD waveforms saved to `simulation/waveforms/` with GTKWave `.gtkw` savefiles in `simulation/configs/`.

---

## 5. Pass Criteria

A stage passes **only** when:
1. All RTL files compile cleanly under `iverilog -g2012 -Wall` (any tool notices explicitly documented).
2. Every unit/integration testbench executes with `0` failures and exit code `0`.
3. VCD waveforms exist, are non-empty, and contain verified signal headers.
4. Reports and documentation reflect **actual measured numbers** only.

---

## 6. Stage 7 Actual Results (`testbench/random/sram_controller_advanced_tb.v`)

Run via `scripts/run_stage7_advanced_verify.ps1` against the **actual** `sram_controller_top` and external `sram_model` across 3 configs (20 directed categories + 120 constrained-random transactions per config + full-memory integrity sweep):

| Config | Seed | Warnings | Total | Passed | Failed | AssertFail | FSM / BST Masks | Applicable Bins |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `CFG_DEFAULT_32B_256_LAT1` | `0x5A170001` | 0 | 1,547 | 1,547 | 0 | 0 | `0xFF` / `0x3F` | 34/34 (100.0%) |
| `CFG_SMALL_16B_48_LAT2` | `0x5A170002` | 0 | 1,228 | 1,228 | 0 | 0 | `0xFF` / `0x3F` | 34/34 (100.0%) |
| `CFG_WIDE_64B_128_LAT3` | `0x5A170003` | 0 | 1,478 | 1,478 | 0 | 0 | `0xFF` / `0x3F` | 34/34 (100.0%) |
| **Stage 7 Total** | — | **0** | **4,253** | **4,253** | **0** | **0** | — | — |

### 6.1 Coverage Scope Disclaimer
- These counts are **explicit software functional coverage bins** implemented in Verilog because Icarus Verilog 12.0 does not support native SystemVerilog `covergroup`/`coverpoint` or SVA.
- They do **not** represent formal coverage closure, code/branch/toggle coverage closure, or ASIC/silicon sign-off.
- Unreachable structural bins were honestly excluded per config: `ERR_ADDR_OOR` when `MEM_DEPTH == 2^ADDR_WIDTH` (depths `256` and `128`), and `MIXED` byte strobe (1 < popcount < `BYTE_EN_W`) on 2-byte `16-bit` words.

### 6.2 Reset and Error-Recovery Investigation Findings
1. **Mid-burst write reset (D15):** Exactly `3 / 12` write beats committed on `sram_we` edges prior to `rst` survived in `sram_model`; the remaining 9 uncommitted/queued beats were aborted and never modified SRAM. `wr_fifo_empty == 1`, `busy == 0`, `cmd_ready == 1` immediately post-reset.
2. **Mid-burst read reset (D16):** Both the `rd_out_valid_r` output stage (beat 0) and `u_rd_fifo` (beat 1+) held unread data prior to `rst`. Asserting active-high synchronous `rst` cleared `rd_data_valid = 0` and `rd_fifo_empty = 1` with zero stale words leaking into subsequent reads, while committed SRAM contents survived.
3. **Mid-burst `ERR_PROTOCOL` abort (D17):** Injecting `sram_addr_err` via `force` during `ST_RD_WAIT_LAT` caused `burst_error = 1`, `error_code = 3'b110`, and stopped the burst at beat 1 (auto-recovering `cmd_ready = 1`). Because `rd_out_valid_r` already held unread beat 0 (and `sync_fifo` has no dedicated flush port), asserting synchronous `rst` clears the stale beat before starting the next read burst.

---

## 7. Stage 8 Master Automated Regression & Performance Results

Executed twice via `scripts/run_full_regression.ps1` (Run 1: `13.502 s`; Run 2: `12.719 s`) with identical pass/fail totals across both runs:

| Stage | Description | Exit | Checks | Passed | Failed | AssertFail | Warn | Run 2 Duration |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `Stage2` | Parameterized SRAM Model | 0 | 509 | 509 | 0 | 0 | 0 | 1.783 s |
| `Stage3` | Synchronous FIFO Architecture | 0 | 682 | 682 | 0 | 0 | 0 | 1.423 s |
| `Stage4` | Controller FSM & Arbitration | 0 | 195 | 195 | 0 | 0 | 0 | 1.440 s |
| `Stage5` | Burst Transaction Engine | 0 | 860 | 860 | 0 | 0 | 0 | 1.677 s |
| `Stage6` | Complete RTL Integration | 0 | 501 | 501 | 0 | 0 | 0 | 1.539 s |
| `Stage7` | Advanced Functional Verification (`0x5A170001..03`) | 0 | 4,253 | 4,253 | 0 | 0 | 0 | 2.989 s |
| `Stage8Perf` | Performance Benchmark Suite | 0 | 165 | 165 | 0 | 0 | 0 | 1.601 s |
| **Grand Total** | **All Stages (0 skipped)** | **0** | **7,165** | **7,165** | **0** | **0** | **0** | **12.719 s** |

### 7.1 Parameter Comparison Analysis (Simulated)
- **Sequential single-beat FSM scheduling:** Because `burst_engine` issues one beat at a time through `u_fsm`, write latency scales as `2 + 4*N` cycles (`WR_1=6`, `WR_4=18`, `WR_8=34`, `WR_16=66`) and read latency scales as `3 + (4 + READ_LATENCY)*N` cycles (`RD_16`: `83`, `99`, `115` for `LAT=1, 2, 3`).
- **Effect of `DATA_WIDTH`:** Beat throughput (`beats/cycle`) is identical across widths at the same latency (`WR_16 = 0.242 beats/cyc` on 16b, 32b, and 64b). **Byte throughput** scales with width on writes (`0.48 → 0.97 → 1.94 bytes/cyc`), while on reads the wider 64-bit config's `READ_LATENCY=3` partially offsets the width gain (`0.32 → 0.77 → 1.11 bytes/cyc`).
- **Effect of host backpressure:** Under 1-of-4 cycle `rd_data_ready`, `RD_16_BP` adds only `+3 cycles` (`83→86`, `99→102`, `115→118`) because the FSM's 5–7 cycle/beat cadence absorbs most host stalls inside `u_rd_fifo` + `rd_out_valid_r`. Under 5-cycle inter-beat write delays (`WR_16_BP`), `WR_16` stretches from `66 → 94 cycles` (`14` stall cycles in `ST_WR_WAIT_DATA`).
- **Effect of `FIFO_DEPTH`:** `FIFO_DEPTH=4` (`CFG_SMALL`) vs. `8` (`CFG_DEFAULT`, `CFG_WIDE`) does not change peak steady-state `beats/cycle` on single-beat-in-flight bursts, though smaller FIFOs increase backpressure sensitivity (`RD_16_BP` recorded `32` stall cycles on `FIFO_DEPTH=4` vs. `24` on `FIFO_DEPTH=8`).
