# ============================================================================
# Stage 6 Automated Complete RTL Integration Script (Windows PowerShell)
# Compiles actual sram_controller_top + all 4 submodules + external sram_model
# across 3 parameter configurations. Returns nonzero on any failure.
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
    "testbench/integration/sram_controller_top_tb.v"
)

$Configs = @(
    @{
        Name   = "CFG_DEFAULT_32B_256_LAT1"
        Params = @(
            "-Psram_controller_top_tb.DATA_WIDTH=32",
            "-Psram_controller_top_tb.ADDR_WIDTH=8",
            "-Psram_controller_top_tb.MEM_DEPTH=256",
            "-Psram_controller_top_tb.READ_LATENCY=1",
            "-Psram_controller_top_tb.FIFO_DEPTH=8",
            "-Psram_controller_top_tb.ARB_MODE=0"
        )
        Vcd    = "simulation/waveforms/sram_controller_top_default.vcd"
        VvpOut = "simulation/sram_controller_top_default.vvp"
    },
    @{
        Name   = "CFG_SMALL_16B_48_LAT2"
        Params = @(
            "-Psram_controller_top_tb.DATA_WIDTH=16",
            "-Psram_controller_top_tb.ADDR_WIDTH=6",
            "-Psram_controller_top_tb.MEM_DEPTH=48",
            "-Psram_controller_top_tb.READ_LATENCY=2",
            "-Psram_controller_top_tb.FIFO_DEPTH=4",
            "-Psram_controller_top_tb.ARB_MODE=1"
        )
        Vcd    = "simulation/waveforms/sram_controller_top_small.vcd"
        VvpOut = "simulation/sram_controller_top_small.vvp"
    },
    @{
        Name   = "CFG_WIDE_64B_128_LAT3"
        Params = @(
            "-Psram_controller_top_tb.DATA_WIDTH=64",
            "-Psram_controller_top_tb.ADDR_WIDTH=7",
            "-Psram_controller_top_tb.MEM_DEPTH=128",
            "-Psram_controller_top_tb.READ_LATENCY=3",
            "-Psram_controller_top_tb.FIFO_DEPTH=8",
            "-Psram_controller_top_tb.ARB_MODE=2"
        )
        Vcd    = "simulation/waveforms/sram_controller_top_wide.vcd"
        VvpOut = "simulation/sram_controller_top_wide.vvp"
    }
)

$Results    = @()
$AnyFailure = $false
$TextReport = @()
$TextReport += "STAGE 6 - COMPLETE RTL INTEGRATION REGRESSION REPORT"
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
    $simOut = @()

    if ($compileExit -eq 0) {
        $ErrorActionPreference = "Continue"
        $simOut = & $Vvp $cfg.VvpOut "+VCD=$($cfg.Vcd)" 2>&1
        $simExit = $LASTEXITCODE
        $ErrorActionPreference = "Stop"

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
        vcd_path         = $cfg.Vcd
        vcd_bytes        = $vcdBytes
    }

    $TextReport += "Config: $($cfg.Name) | CompileExit=$compileExit Warnings=$compileWarnings | SimExit=$simExit | Total=$total Passed=$passed Failed=$failed | Status=$status | VCD=$vcdBytes bytes"
    if ($compileOut) { $TextReport += "  CompileOutput: $($compileOut -join ' | ')" }
    $simOut | Where-Object { $_ -match "WARNING:|FAIL|ERR" } | ForEach-Object { $TextReport += "  SimNotice: $_" }

    Write-Host "    Status=$status | Total=$total Passed=$passed Failed=$failed | Warnings=$compileWarnings | VCD=$vcdBytes bytes"
}

$TotalAll  = ($Results | Measure-Object -Property total_tests -Sum).Sum
$PassedAll = ($Results | Measure-Object -Property passed -Sum).Sum
$FailedAll = ($Results | Measure-Object -Property failed -Sum).Sum

$TextReport += "================================================================================"
$TextReport += "GRAND TOTAL: Total=$TotalAll Passed=$PassedAll Failed=$FailedAll | Overall=$(if ($AnyFailure) {'FAIL'} else {'PASS'})"
$TextReport | Set-Content -Path "reports/regression/stage6_integration_report.txt" -Encoding UTF8

[PSCustomObject]@{
    stage        = "Stage 6 - Complete RTL Integration"
    timestamp    = (Get-Date -Format "o")
    total_tests  = $TotalAll
    total_passed = $PassedAll
    total_failed = $FailedAll
    overall      = $(if ($AnyFailure) { "FAIL" } else { "PASS" })
    configs      = $Results
} | ConvertTo-Json -Depth 5 | Set-Content -Path "reports/regression/stage6_integration_summary.json" -Encoding UTF8

if ($AnyFailure) {
    Write-Host "STAGE 6 INTEGRATION: FAILED"
    exit 1
} else {
    Write-Host "STAGE 6 INTEGRATION: ALL $TotalAll TESTS PASSED ACROSS $($Configs.Count) CONFIGS"
    exit 0
}
