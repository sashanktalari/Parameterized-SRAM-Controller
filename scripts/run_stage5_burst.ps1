# ============================================================================
# Stage 5 Automated Burst Transaction Engine Verification Script
# Tests burst_engine integrated with real Stage 2 sram_model, Stage 3 sync_fifo,
# and Stage 4 sram_controller_fsm across 3 parameter configurations.
# Captures functional results AND measured latency / throughput metrics.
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
    "testbench/unit/burst_engine_tb.v"
)

$Configs = @(
    @{
        Name   = "CFG_DEFAULT_LAT1"
        Params = @(
            "-Pburst_engine_tb.DATA_WIDTH=32",
            "-Pburst_engine_tb.ADDR_WIDTH=8",
            "-Pburst_engine_tb.MEM_DEPTH=256",
            "-Pburst_engine_tb.READ_LATENCY=1",
            "-Pburst_engine_tb.FIFO_DEPTH=8"
        )
        Vcd    = "simulation/waveforms/burst_engine_cfg_default.vcd"
        VvpOut = "simulation/burst_engine_cfg_default.vvp"
    },
    @{
        Name   = "CFG_NONPOW2_LAT2"
        Params = @(
            "-Pburst_engine_tb.DATA_WIDTH=16",
            "-Pburst_engine_tb.ADDR_WIDTH=6",
            "-Pburst_engine_tb.MEM_DEPTH=48",
            "-Pburst_engine_tb.READ_LATENCY=2",
            "-Pburst_engine_tb.FIFO_DEPTH=4"
        )
        Vcd    = "simulation/waveforms/burst_engine_cfg_nonpow2_lat2.vcd"
        VvpOut = "simulation/burst_engine_cfg_nonpow2_lat2.vvp"
    },
    @{
        Name   = "CFG_WIDE_LAT3"
        Params = @(
            "-Pburst_engine_tb.DATA_WIDTH=64",
            "-Pburst_engine_tb.ADDR_WIDTH=7",
            "-Pburst_engine_tb.MEM_DEPTH=128",
            "-Pburst_engine_tb.READ_LATENCY=3",
            "-Pburst_engine_tb.FIFO_DEPTH=8"
        )
        Vcd    = "simulation/waveforms/burst_engine_cfg_wide_lat3.vcd"
        VvpOut = "simulation/burst_engine_cfg_wide_lat3.vvp"
    }
)

$Results    = @()
$AnyFailure = $false
$TextReport = @()
$TextReport += "STAGE 5 - BURST TRANSACTION ENGINE REGRESSION & PERFORMANCE REPORT"
$TextReport += "Timestamp: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
$TextReport += "================================================================================"

foreach ($cfg in $Configs) {
    Write-Host ">>> Running $($cfg.Name) ..."
    $compileArgs = @("-g2012", "-Wall", "-o", $cfg.VvpOut) + $cfg.Params + $RtlFiles

    $ErrorActionPreference = "Continue"
    $compileOut = & $Iverilog @compileArgs 2>&1
    $compileExit = $LASTEXITCODE
    $ErrorActionPreference = "Stop"

    $compileWarnings = @($compileOut | Where-Object { $_ -match "warning:" }).Count
    $simExit = -1; $total = 0; $passed = 0; $failed = 0; $status = "COMPILE_FAIL"
    $perfLine = ""
    $simOut = @()

    if ($compileExit -eq 0) {
        $ErrorActionPreference = "Continue"
        $simOut = & $Vvp $cfg.VvpOut "+VCD=$($cfg.Vcd)" 2>&1
        $simExit = $LASTEXITCODE
        $ErrorActionPreference = "Stop"

        $perfLine = ($simOut | Where-Object { $_ -match "PERF \|" } | Select-Object -Last 1)
        $summaryLine = $simOut | Where-Object { $_ -match "Total=(\d+)\s+Passed=(\d+)\s+Failed=(\d+)\s+\|\s+(PASS|FAIL)" } | Select-Object -Last 1
        if ($summaryLine -match "Total=(\d+)\s+Passed=(\d+)\s+Failed=(\d+)\s+\|\s+(PASS|FAIL)") {
            $total  = [int]$Matches[1]
            $passed = [int]$Matches[2]
            $failed = [int]$Matches[3]
            $status = $Matches[4]
        } else {
            $status = "NO_SUMMARY"
        }

        if ($simExit -ne 0 -or $failed -ne 0 -or $status -ne "PASS") {
            $AnyFailure = $true
        }
    } else {
        $AnyFailure = $true
    }

    $vcdBytes = 0
    if (Test-Path $cfg.Vcd) { $vcdBytes = (Get-Item $cfg.Vcd).Length }

    $Results += [PSCustomObject]@{
        config           = $cfg.Name
        compile_exit     = $compileExit
        compile_warnings = $compileWarnings
        sim_exit         = $simExit
        total_tests      = $total
        passed           = $passed
        failed           = $failed
        status           = $status
        perf             = "$perfLine".Trim()
        vcd_path         = $cfg.Vcd
        vcd_bytes        = $vcdBytes
    }

    $TextReport += "Config: $($cfg.Name) | CompileExit=$compileExit Warnings=$compileWarnings | SimExit=$simExit | Total=$total Passed=$passed Failed=$failed | Status=$status | VCD=$vcdBytes bytes"
    if ($perfLine)   { $TextReport += "  $($perfLine.Trim())" }
    if ($compileOut) { $TextReport += "  CompileOutput: $($compileOut -join ' | ')" }
    $simOut | Where-Object { $_ -match "WARNING:|FAIL|ERR" } | ForEach-Object { $TextReport += "  SimNotice: $_" }

    Write-Host "    Status=$status | Total=$total Passed=$passed Failed=$failed | Warnings=$compileWarnings | VCD=$vcdBytes bytes"
    if ($perfLine) { Write-Host "    $($perfLine.Trim())" }
}

$TotalAll  = ($Results | Measure-Object -Property total_tests -Sum).Sum
$PassedAll = ($Results | Measure-Object -Property passed -Sum).Sum
$FailedAll = ($Results | Measure-Object -Property failed -Sum).Sum

$TextReport += "================================================================================"
$TextReport += "GRAND TOTAL: Total=$TotalAll Passed=$PassedAll Failed=$FailedAll | Overall=$(if ($AnyFailure) {'FAIL'} else {'PASS'})"
$TextReport | Set-Content -Path "reports/regression/stage5_burst_report.txt" -Encoding UTF8

[PSCustomObject]@{
    stage        = "Stage 5 - Burst Transaction Engine"
    timestamp    = (Get-Date -Format "o")
    total_tests  = $TotalAll
    total_passed = $PassedAll
    total_failed = $FailedAll
    overall      = $(if ($AnyFailure) { "FAIL" } else { "PASS" })
    configs      = $Results
} | ConvertTo-Json -Depth 5 | Set-Content -Path "reports/regression/stage5_burst_summary.json" -Encoding UTF8

if ($AnyFailure) {
    Write-Host "STAGE 5 REGRESSION: FAILED"
    exit 1
} else {
    Write-Host "STAGE 5 REGRESSION: ALL $TotalAll TESTS PASSED ACROSS $($Configs.Count) CONFIGS"
    exit 0
}
