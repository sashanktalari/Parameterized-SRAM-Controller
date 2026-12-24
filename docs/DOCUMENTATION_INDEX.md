# Documentation Index — Advanced Parameterized SRAM Controller

Complete inventory of project documentation, diagrams, visual assets, and verified machine/human-readable reports inside `D:\xilix\Advanced_SRAM_Controller`.

---

## Core Project Documentation

| Document | Path | Purpose |
| :--- | :--- | :--- |
| **Project Landing Page** | [`README.md`](../README.md) | Overview, architecture, RTL module list, verified results, Windows commands, limitations |
| **Full Engineering Report** | [`docs/Advanced_SRAM_Controller_Engineering_Report.md`](Advanced_SRAM_Controller_Engineering_Report.md) | Comprehensive 29-section technical report covering architecture, RTL, verification, regression, and performance |
| **Development Roadmap** | [`docs/ROADMAP.md`](ROADMAP.md) | 10-stage development tracker and completion checklist |
| **Documentation Index** | [`docs/DOCUMENTATION_INDEX.md`](DOCUMENTATION_INDEX.md) | This catalog of project docs, diagrams, images, and reports |

---

## Architecture & Specifications

| Document | Path | Purpose |
| :--- | :--- | :--- |
| **System Architecture** | [`docs/architecture/System_Architecture.md`](architecture/System_Architecture.md) | Module hierarchy, clock/reset design, data flows, engineering decisions |
| **Diagrams & Timing** | [`docs/architecture/Diagrams_and_Timing.md`](architecture/Diagrams_and_Timing.md) | Mermaid block, connection, write/read path, FSM, burst sequence, recovery diagrams, and text timing waveforms |
| **Interface & Parameter Spec** | [`docs/specifications/Interface_and_Parameter_Spec.md`](specifications/Interface_and_Parameter_Spec.md) | All public ports, parameters, widths, handshake rules, and recovery semantics |
| **FSM & Error Handling Spec** | [`docs/specifications/FSM_and_Error_Handling_Spec.md`](specifications/FSM_and_Error_Handling_Spec.md) | 8-state FSM encoding, arbitration policies, error codes, reset behavior |
| **Verification Strategy** | [`docs/verification/Verification_Strategy.md`](verification/Verification_Strategy.md) | Layered test plan, golden model, assertions, Stage 7 coverage & Stage 8 regression results |

---

## Vector Diagrams & Data-Driven Charts (`images/`)

| Asset | Path | Source |
| :--- | :--- | :--- |
| **Architecture Overview** | [`images/architecture_overview.svg`](../images/architecture_overview.svg) | Matches actual `sram_controller_top.v` hierarchy & external `sram_model.v` |
| **Burst Latency Scaling** | [`images/burst_latency_scaling.svg`](../images/burst_latency_scaling.svg) | Generated from `reports/performance/performance_summary.json` |
| **Throughput (Bytes/Cycle)** | [`images/throughput_bytes_per_cycle.svg`](../images/throughput_bytes_per_cycle.svg) | Generated from `reports/performance/performance_summary.json` |
| **Regression Summary Chart** | [`images/regression_summary_chart.svg`](../images/regression_summary_chart.svg) | Generated from `reports/regression/full_regression_summary.json` |

---

## Verified Reports (`reports/`)

| Report | Path | Contents |
| :--- | :--- | :--- |
| **Master Regression (TXT)** | [`reports/regression/full_regression_report.txt`](../reports/regression/full_regression_report.txt) | Stages 2–7 + Stage 8 perf totals (`7,165 / 7,165 PASS`) |
| **Master Regression (JSON)** | [`reports/regression/full_regression_summary.json`](../reports/regression/full_regression_summary.json) | Machine-readable master regression summary (UTF-8 BOM) |
| **Performance Report (TXT)** | [`reports/performance/performance_analysis_report.txt`](../reports/performance/performance_analysis_report.txt) | Simulated latency, cyc/beat, beats/cyc, B/cyc, idle & stall tables |
| **Performance Report (JSON)** | [`reports/performance/performance_summary.json`](../reports/performance/performance_summary.json) | Machine-readable benchmark metrics across 3 configs × 10 scenarios |
| **Stage 2–7 Reports** | `reports/regression/stage{2..7}_*.{txt,json}` | Per-stage verification reports and summaries |
| **Console Logs** | `reports/regression/full_run_*.log`, `stage7_adv_*.log`, `reports/performance/perf_*.log` | Raw captured simulation logs |

---

## Waveform References (`simulation/waveforms/`)

VCD waveforms exist and headers were verified programmatically; **interactive GTKWave GUI screenshots were not captured.** Open any file manually via:

```powershell
D:\xilix\iverilog\gtkwave\bin\gtkwave.exe simulation/waveforms/<file>.vcd
```

- Stage 2: `sram_model_cfg_{default,small_lat2,wide_lat3,init_hex}.vcd`
- Stage 3: `sync_fifo_cfg_{default,small,wide}.vcd`
- Stage 4: `sram_controller_fsm_{rr_lat1,rdprio_lat2,wrprio_lat3}.vcd`
- Stage 5: `burst_engine_cfg_{default,nonpow2_lat2,wide_lat3}.vcd`
- Stage 6: `sram_controller_top_{default,small,wide}.vcd`
- Stage 7: `sram_controller_adv_{default,small,wide}.vcd`
- Stage 8: `sram_controller_perf_{default,small,wide}.vcd`
