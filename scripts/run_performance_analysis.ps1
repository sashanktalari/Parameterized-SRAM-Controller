# ============================================================================
# Stage 8 Performance Analysis Runner (Windows PowerShell)
# Runs testbench/integration/sram_controller_perf_tb.v across the 3 approved
# configurations and writes human- & machine-readable reports under
# reports/performance/. Returns nonzero exit code on any failure.
# ============================================================================

$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $ProjectRoot

$Iverilog = "D:\xilix\iverilog\bin\iverilog.exe"
$Vvp      = "D:\xilix\iverilog\bin\vvp.exe"

if (-not (Test-Path $Iverilog)) { $Iverilog = "iverilog" }
if (-not (Test-Path $Vvp))      { $Vvp      = "vvp" }

$RtlFiles = @(
    "rtl/memory/sram_model.v",
    "rtl/fifo/sync_fifo.v",
    "rtl/control/sram_controller_fsm.v",
    "rtl/core/burst_engine.v",
    "rtl/core/sram_controller_top.v",
    "testbench/integration/sram_controller_perf_tb.v"
)

$Configs = @(
    @{
        Name       = "CFG_DEFAULT_32B_256_LAT1"
        DataWidth  = 32; Depth = 256; Lat = 1; FifoDepth = 8; Arb = 0
        Params     = @(
            "-Psram_controller_perf_tb.DATA_WIDTH=32",
            "-Psram_controller_perf_tb.ADDR_WIDTH=8",
            "-Psram_controller_perf_tb.MEM_DEPTH=256",
            "-Psram_controller_perf_tb.READ_LATENCY=1",
            "-Psram_controller_perf_tb.FIFO_DEPTH=8",
            "-Psram_controller_perf_tb.ARB_MODE=0"
        )
        Vcd    = "simulation/waveforms/sram_controller_perf_default.vcd"
        VvpOut = "simulation/sram_controller_perf_default.vvp"
        Log    = "reports/performance/perf_default.log"
    },
    @{
        Name       = "CFG_SMALL_16B_48_LAT2"
        DataWidth  = 16; Depth = 48; Lat = 2; FifoDepth = 4; Arb = 1
        Params     = @(
            "-Psram_controller_perf_tb.DATA_WIDTH=16",
            "-Psram_controller_perf_tb.ADDR_WIDTH=6",
            "-Psram_controller_perf_tb.MEM_DEPTH=48",
            "-Psram_controller_perf_tb.READ_LATENCY=2",
            "-Psram_controller_perf_tb.FIFO_DEPTH=4",
            "-Psram_controller_perf_tb.ARB_MODE=1"
        )
        Vcd    = "simulation/waveforms/sram_controller_perf_small.vcd"
        VvpOut = "simulation/sram_controller_perf_small.vvp"
        Log    = "reports/performance/perf_small.log"
    },
    @{
        Name       = "CFG_WIDE_64B_128_LAT3"
        DataWidth  = 64; Depth = 128; Lat = 3; FifoDepth = 8; Arb = 2
        Params     = @(
            "-Psram_controller_perf_tb.DATA_WIDTH=64",
            "-Psram_controller_perf_tb.ADDR_WIDTH=7",
            "-Psram_controller_perf_tb.MEM_DEPTH=128",
            "-Psram_controller_perf_tb.READ_LATENCY=3",
            "-Psram_controller_perf_tb.FIFO_DEPTH=8",
            "-Psram_controller_perf_tb.ARB_MODE=2"
        )
        Vcd    = "simulation/waveforms/sram_controller_perf_wide.vcd"
        VvpOut = "simulation/sram_controller_perf_wide.vvp"
        Log    = "reports/performance/perf_wide.log"
    }
)

$AllResults = @()
$AnyFailure = $false
$TextReport = @()
$TextReport += "STAGE 8 - PERFORMANCE ANALYSIS REPORT (SIMULATED MEASUREMENTS)"
$TextReport += "Timestamp: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
$TextReport += "Measurement Start: rising edge of cmd_valid && cmd_ready handshake"
$TextReport += "Measurement End:   WR = rising edge of burst_done; RD = last host beat & !busy"
$TextReport += "Note: All numbers are measured in Icarus Verilog 12.0 RTL simulation (not derived formulas)."
$TextReport += "================================================================================"

foreach ($cfg in $Configs) {
    Write-Host ">>> Benchmarking $($cfg.Name) ..."
    $compileArgs = @("-g2012", "-Wall", "-o", $cfg.VvpOut) + $cfg.Params + $RtlFiles

    $ErrorActionPreference = "Continue"
    $compileOut  = & $Iverilog @compileArgs 2>&1
    $compileExit = $LASTEXITCODE
    $ErrorActionPreference = "Stop"

    $compileWarnings = @($compileOut | Where-Object { $_ -match "warning:" }).Count
    $simExit = -1; $total = 0; $passed = 0; $failed = 0; $status = "COMPILE_FAIL"
    $metrics = @()

    if ($compileExit -eq 0) {
        $ErrorActionPreference = "Continue"
        $simOut  = & $Vvp $cfg.VvpOut "+VCD=$($cfg.Vcd)" 2>&1
        $simExit = $LASTEXITCODE
        $ErrorActionPreference = "Stop"

        $simOut | Set-Content -Path $cfg.Log -Encoding UTF8

        $summaryLine = $simOut | Where-Object { $_ -match "Total=(\d+)\s+Passed=(\d+)\s+Failed=(\d+)\s+\|\s+(PASS|FAIL)" } | Select-Object -Last 1
        if ($summaryLine -match "Total=(\d+)\s+Passed=(\d+)\s+Failed=(\d+)\s+\|\s+(PASS|FAIL)") {
            $total  = [int]$Matches[1]
            $passed = [int]$Matches[2]
            $failed = [int]$Matches[3]
            $status = $Matches[4]
        } else {
            $status = "NO_SUMMARY"
        }

        foreach ($line in $simOut) {
            if ($line -match "METRIC\s+\|\s+name=(\S+)\s+beats=(\d+)\s+cycles=(\d+)\s+cyc_per_beat=([0-9.]+)\s+beats_per_cyc=([0-9.]+)\s+bytes_per_cyc=([0-9.]+)\s+idle=(\d+)\s+stall=(\d+)") {
                $metrics += [PSCustomObject]@{
                    scenario       = $Matches[1]
                    beats          = [int]$Matches[2]
                    total_cycles   = [int]$Matches[3]
                    cyc_per_beat   = [double]$Matches[4]
                    beats_per_cyc  = [double]$Matches[5]
                    bytes_per_cyc  = [double]$Matches[6]
                    idle_cycles    = [int]$Matches[7]
                    stall_cycles   = [int]$Matches[8]
                }
            }
        }

        if ($simExit -ne 0 -or $failed -ne 0 -or $status -ne "PASS") {
            $AnyFailure = $true
        }
    } else {
        $compileOut | Set-Content -Path $cfg.Log -Encoding UTF8
        $AnyFailure = $true
    }

    $vcdBytes = 0
    if (Test-Path $cfg.Vcd) { $vcdBytes = (Get-Item $cfg.Vcd).Length }

    $AllResults += [PSCustomObject]@{
        config           = $cfg.Name
        data_width       = $cfg.DataWidth
        mem_depth        = $cfg.Depth
        read_latency     = $cfg.Lat
        fifo_depth       = $cfg.FifoDepth
        arb_mode         = $cfg.Arb
        compile_exit     = $compileExit
        compile_warnings = $compileWarnings
        sim_exit         = $simExit
        total_checks     = $total
        passed           = $passed
        failed           = $failed
        status           = $status
        vcd_path         = $cfg.Vcd
        vcd_bytes        = $vcdBytes
        log_path         = $cfg.Log
        metrics          = $metrics
    }

    $TextReport += ""
    $TextReport += "Config: $($cfg.Name) | DATA=$($cfg.DataWidth) DEPTH=$($cfg.Depth) LAT=$($cfg.Lat) FIFO=$($cfg.FifoDepth) ARB=$($cfg.Arb) | Checks=$passed/$total Warnings=$compileWarnings Status=$status"
    $TextReport += ("  {0,-10} {1,6} {2,7} {3,10} {4,11} {5,11} {6,6} {7,7}" -f "Scenario", "Beats", "Cycles", "Cyc/Beat", "Beats/Cyc", "Bytes/Cyc", "Idle", "Stall")
    foreach ($m in $metrics) {
        $TextReport += ("  {0,-10} {1,6} {2,7} {3,10:F2} {4,11:F3} {5,11:F2} {6,6} {7,7}" -f `
            $m.scenario, $m.beats, $m.total_cycles, $m.cyc_per_beat, $m.beats_per_cyc, $m.bytes_per_cyc, $m.idle_cycles, $m.stall_cycles)
    }
    Write-Host "    Status=$status | Checks=$passed/$total | Warnings=$compileWarnings | Scenarios=$($metrics.Count)"
}

$TotalChecks  = ($AllResults | Measure-Object -Property total_checks -Sum).Sum
$TotalPassed  = ($AllResults | Measure-Object -Property passed -Sum).Sum
$TotalFailed  = ($AllResults | Measure-Object -Property failed -Sum).Sum

$TextReport += ""
$TextReport += "================================================================================"
$TextReport += "GRAND TOTAL CHECKS: Total=$TotalChecks Passed=$TotalPassed Failed=$TotalFailed | Overall=$(if ($AnyFailure) {'FAIL'} else {'PASS'})"
$TextReport | Set-Content -Path "reports/performance/performance_analysis_report.txt" -Encoding UTF8

[PSCustomObject]@{
    stage               = "Stage 8 - Performance Analysis"
    timestamp           = (Get-Date -Format "o")
    measurement_start   = "rising edge of cmd_valid && cmd_ready"
    measurement_end     = "WR: burst_done edge; RD: final rd_data_valid && rd_data_ready & !busy"
    total_checks        = $TotalChecks
    total_passed        = $TotalPassed
    total_failed        = $TotalFailed
    overall             = $(if ($AnyFailure) { "FAIL" } else { "PASS" })
    configs             = $AllResults
} | ConvertTo-Json -Depth 6 | Set-Content -Path "reports/performance/performance_summary.json" -Encoding UTF8

if ($AnyFailure) {
    Write-Host "STAGE 8 PERFORMANCE ANALYSIS: FAILED"
    exit 1
} else {
    Write-Host "STAGE 8 PERFORMANCE ANALYSIS: ALL $TotalChecks CHECKS PASSED ACROSS $($Configs.Count) CONFIGS"
    exit 0
}
