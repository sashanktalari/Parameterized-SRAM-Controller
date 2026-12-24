# Advanced Parameterized SRAM Controller

A modular, synthesizable **Verilog-2001** single-port synchronous SRAM controller featuring independent read/write synchronous FIFOs, a burst transaction engine, configurable request arbitration, atomic bounds validation, cycle-accurate read latency handling, an automated multi-configuration regression suite, and simulated performance profiling.

> **Current Status:** **Stage 9 / 10 Complete** — Full regression passes **7,165 / 7,165 checks** (**0 assertion failures**, **0 compiler warnings**, **0 skipped stages**). Complete engineering documentation generated. Awaiting approval before Stage 10.

*Scope note: All verification and performance results are from RTL simulation in Icarus Verilog 12.0. No formal verification, formal coverage closure, ASIC synthesis, timing closure, FPGA implementation, or silicon validation is claimed.*

---

## Key Features

- **Synthesizable Modular RTL (Verilog-2001):** Strictly separated from simulation-only code and external SRAM storage (`sram_model.v` stays outside `sram_controller_top.v`).
- **Configurable Parameters:** `DATA_WIDTH`, `ADDR_WIDTH`, `MEM_DEPTH` (including non-power-of-two depths), `READ_LATENCY`, `FIFO_DEPTH`, `MAX_BURST_LEN`, `BURST_LEN_W`, and `ARB_MODE`.
- **Independent Read & Write FIFOs:** Packs `{wr_strb, wr_data}` in `u_wr_fifo` to preserve byte-lane alignment; `rd_out_valid_r` adapts synchronous 1-cycle registered `rd_data` into a bubble-free AXI-Stream-like `valid`/`ready` output (`FIFO_DEPTH + 1` effective read buffering).
- **Burst Transaction Engine:** Encodes `beats = cmd_len + 1` (`1..MAX_BURST_LEN`), validates burst length/address/boundary atomically using wide overflow-safe arithmetic, and generates AXI-safe `VALID` outputs.
- **8-State Controller FSM & Arbiter:** Supports Round-Robin (`0`), Read-Priority (`1`), and Write-Priority (`2`) arbitration, space reservation before `sram_re`, and a `READ_LATENCY` timeout guard (`ERR_PROTOCOL`).
- **Automated Regression & Performance Suite:** Single PowerShell command runs Stages 2–7 and Stage 8 performance benchmarks, emitting validated JSON reports, logs, and VCD waveforms.

---

## Architecture Overview

![Integrated RTL Hierarchy](images/architecture_overview.svg)

See [`docs/architecture/Diagrams_and_Timing.md`](docs/architecture/Diagrams_and_Timing.md) for complete Mermaid block, data-path, FSM, burst-sequence, recovery, and timing diagrams.

---

## Technologies & Verified Environment

| Tool | Version / Path |
| :--- | :--- |
| Operating System | Microsoft Windows 11 (`10.0.26300.0`) |
| Icarus Verilog | `12.0 (devel) (s20150603-1539-g2693dd32b)` (`D:\xilix\iverilog\bin\iverilog.exe`) |
| Simulation Runtime (`vvp`) | `12.0 (devel)` (`D:\xilix\iverilog\bin\vvp.exe`) |
| GTKWave | `D:\xilix\iverilog\gtkwave\bin\gtkwave.exe` (binary present; GUI screenshots not captured) |
| Python | `3.13.15` |
| Git | `2.55.0.windows.4` |

---

## RTL Module List

| Module | File | Stage | Description |
| :--- | :--- | :---: | :--- |
| `sram_model` | [`rtl/memory/sram_model.v`](rtl/memory/sram_model.v) | 2 | External single-port sync SRAM with byte enables, `READ_LATENCY`, `addr_err` |
| `sync_fifo` | [`rtl/fifo/sync_fifo.v`](rtl/fifo/sync_fifo.v) | 3 | Parameterized sync FIFO with registered `rd_data`, occupancy, overflow/underflow |
| `sram_controller_fsm` | [`rtl/control/sram_controller_fsm.v`](rtl/control/sram_controller_fsm.v) | 4 | 8-state single-beat FSM, 3 arbitration modes, latency timeout guard |
| `burst_engine` | [`rtl/core/burst_engine.v`](rtl/core/burst_engine.v) | 5 | 6-state burst coordinator, overflow-safe range/length validation |
| `sram_controller_top` | [`rtl/core/sram_controller_top.v`](rtl/core/sram_controller_top.v) | 6 | Integrated top level + `rd_out_valid_r` read adapter (SRAM kept external) |

---

## Verified Parameter Configurations

| Config ID | `DATA_WIDTH` | `ADDR_WIDTH` / `MEM_DEPTH` | `READ_LATENCY` | `FIFO_DEPTH` | `ARB_MODE` | Stage 7 Seed |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| `CFG_DEFAULT_32B_256_LAT1` | 32 | 8 / 256 | 1 | 8 | 0 (Round-Robin) | `0x5A170001` |
| `CFG_SMALL_16B_48_LAT2` | 16 | 6 / 48 (non-pow2) | 2 | 4 | 1 (Read-Priority) | `0x5A170002` |
| `CFG_WIDE_64B_128_LAT3` | 64 | 7 / 128 | 3 | 8 | 2 (Write-Priority) | `0x5A170003` |

---

## Verification & Regression Results

![Master Regression Summary](images/regression_summary_chart.svg)

| Stage | Suite | Exit | Total | Passed | Failed | AssertFail | Warn | Run 2 Duration |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `Stage2` | Parameterized SRAM Model | 0 | 509 | 509 | 0 | 0 | 0 | 1.783 s |
| `Stage3` | Synchronous FIFO Architecture | 0 | 682 | 682 | 0 | 0 | 0 | 1.423 s |
| `Stage4` | Controller FSM & Arbitration | 0 | 195 | 195 | 0 | 0 | 0 | 1.440 s |
| `Stage5` | Burst Transaction Engine | 0 | 860 | 860 | 0 | 0 | 0 | 1.677 s |
| `Stage6` | Complete RTL Integration | 0 | 501 | 501 | 0 | 0 | 0 | 1.539 s |
| `Stage7` | Advanced Functional Verification | 0 | 4,253 | 4,253 | 0 | 0 | 0 | 2.989 s |
| `Stage8Perf` | Performance Benchmark Suite | 0 | 165 | 165 | 0 | 0 | 0 | 1.601 s |
| **Grand Total** | **All Stages (0 skipped)** | **0** | **7,165** | **7,165** | **0** | **0** | **0** | **12.719 s** |

- **Stage 7 Software Coverage Bins:** `34/34 (100.0%)` applicable bins hit per config (`FSM_mask=0xFF`, `BST_mask=0x3F`). *Explicit software counters only — not formal coverage closure.*
- **Reproducibility:** Two consecutive runs of `run_full_regression.ps1` produced identical pass/fail/warning counts (`13.502 s` and `12.719 s`).
- **JSON Validation:** All 8 JSON reports under `reports/` parse cleanly via Python `json.load(..., encoding='utf-8-sig')`.

---

## Performance Highlights (Simulated)

![Burst Latency Scaling](images/burst_latency_scaling.svg)

| Config (`DATA`/`DEPTH`/`LAT`/`FIFO`) | `WR_1` | `RD_1` | `WR_16` (cyc / B/cyc) | `RD_16` (cyc / B/cyc) | `RD_16_BP` (cyc / stall) | `WR_16_BP` (cyc / stall) |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| `CFG_DEFAULT_32B_256_LAT1` (32b/256/1/8) | 6 cyc | 8 cyc | 66 cyc / 0.97 | 83 cyc / 0.77 | 86 cyc / 24 | 94 cyc / 14 |
| `CFG_SMALL_16B_48_LAT2` (16b/48/2/4) | 6 cyc | 9 cyc | 66 cyc / 0.48 | 99 cyc / 0.32 | 102 cyc / 32 | 94 cyc / 14 |
| `CFG_WIDE_64B_128_LAT3` (64b/128/3/8) | 6 cyc | 10 cyc | 66 cyc / 1.94 | 115 cyc / 1.11 | 118 cyc / 24 | 94 cyc / 14 |

- Write burst latency scales as `2 + 4 × N` cycles; read burst latency scales as `3 + (4 + READ_LATENCY) × N` cycles due to sequential single-beat FSM scheduling.
- Beat throughput is identical across widths at equal latency; byte throughput scales linearly on writes (`0.48 → 0.97 → 1.94 B/cyc`), while `READ_LATENCY=3` reduces the 64-bit read gain (`1.11` vs. `0.77 B/cyc`, **1.44×** instead of 2.0×).

---

## Repository Structure

```text
Advanced_SRAM_Controller/
├── rtl/
│   ├── core/               # burst_engine.v, sram_controller_top.v
│   ├── fifo/               # sync_fifo.v
│   ├── memory/             # sram_model.v
│   └── control/            # sram_controller_fsm.v
├── testbench/
│   ├── unit/               # sram_model_tb.v, sync_fifo_tb.v, sram_controller_fsm_tb.v, burst_engine_tb.v
│   ├── integration/        # sram_controller_top_tb.v, sram_controller_perf_tb.v
│   └── random/             # sram_controller_advanced_tb.v
├── scripts/                # run_stage{2..7}_*.ps1, run_performance_analysis.ps1, run_full_regression.ps1
├── simulation/
│   ├── programs/           # sram_init_demo.hex
│   └── waveforms/          # Generated .vcd waveform files
├── reports/
│   ├── regression/         # Stage 2–7 & master full regression TXT/JSON/logs
│   └── performance/        # performance_analysis_report.txt, performance_summary.json, logs
├── docs/
│   ├── architecture/       # System_Architecture.md, Diagrams_and_Timing.md
│   ├── specifications/     # Interface_and_Parameter_Spec.md, FSM_and_Error_Handling_Spec.md
│   ├── verification/       # Verification_Strategy.md
│   ├── Advanced_SRAM_Controller_Engineering_Report.md
│   ├── DOCUMENTATION_INDEX.md
│   └── ROADMAP.md
├── images/                 # SVG architecture diagram & data-driven charts
├── .gitignore
└── README.md
```

---

## Running Simulations on Windows

### Prerequisites
- Install **Icarus Verilog 12.0** (with GTKWave) — scripts default to `D:\xilix\iverilog\bin\iverilog.exe` and `vvp.exe`, falling back to `PATH`.
- PowerShell 5.1 (built into Windows 11).

### Exact Master Regression Command
Run from the project root (`D:\xilix\Advanced_SRAM_Controller`):

```powershell
powershell -ExecutionPolicy Bypass -File scripts/run_full_regression.ps1
```

### Individual Stage Scripts
```powershell
powershell -ExecutionPolicy Bypass -File scripts/run_stage2_sram.ps1
powershell -ExecutionPolicy Bypass -File scripts/run_stage3_fifo.ps1
powershell -ExecutionPolicy Bypass -File scripts/run_stage4_controller.ps1
powershell -ExecutionPolicy Bypass -File scripts/run_stage5_burst.ps1
powershell -ExecutionPolicy Bypass -File scripts/run_stage6_integration.ps1
powershell -ExecutionPolicy Bypass -File scripts/run_stage7_advanced_verify.ps1
powershell -ExecutionPolicy Bypass -File scripts/run_performance_analysis.ps1
```

### Viewing Waveforms in GTKWave
```powershell
D:\xilix\iverilog\gtkwave\bin\gtkwave.exe simulation/waveforms/sram_controller_top_default.vcd
```

---

## Documentation Links

- [**Full Engineering Report (29 Sections)**](docs/Advanced_SRAM_Controller_Engineering_Report.md)
- [**Documentation Index**](docs/DOCUMENTATION_INDEX.md)
- [**Architecture, Mermaid & Timing Diagrams**](docs/architecture/Diagrams_and_Timing.md)
- [**System Architecture**](docs/architecture/System_Architecture.md)
- [**Interface & Parameter Specification**](docs/specifications/Interface_and_Parameter_Spec.md)
- [**FSM & Error Handling Specification**](docs/specifications/FSM_and_Error_Handling_Spec.md)
- [**Verification Strategy & Results**](docs/verification/Verification_Strategy.md)
- [**10-Stage Roadmap**](docs/ROADMAP.md)

---

## Known Limitations

- Simulation-only verification in Icarus Verilog 12.0 (no formal verification, synthesis, timing closure, FPGA, or silicon claims).
- Single-beat-in-flight FSM scheduling limits burst throughput (`4` cycles/beat write; `4 + READ_LATENCY` cycles/beat read).
- No dedicated flush input on `sync_fifo`; mid-burst read-abort recovery relies on active-high synchronous `rst` (preserves committed external SRAM contents).
- Single synchronous clock domain (no async CDC FIFO).
- PowerShell 5.1 writes UTF-8 JSON with a BOM (`utf-8-sig`); interactive GTKWave GUI screenshots were not captured.

## Future Improvements

- Pipelined burst execution in `u_fsm` approaching `1 beat/cycle` peak throughput.
- Optional synchronous FIFO `flush` port for non-reset abort recovery.
- Dual-clock asynchronous FIFO variant for CDC designs and AXI4-Lite / Wishbone bus wrappers.
- Yosys synthesis/lint checks, SymbiYosys formal properties, and saved GTKWave `.gtkw` layouts.

---

## Next Step

Await approval of Stage 9, then begin **Stage 10 — Final Quality Audit and Publication**.
