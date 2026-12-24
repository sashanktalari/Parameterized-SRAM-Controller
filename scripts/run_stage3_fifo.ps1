# ============================================================================
# Stage 3 Automated Synchronous FIFO Verification Script (Windows PowerShell)
# Compiles and simulates 3 parameter configurations using Icarus Verilog 12.0,
# saves VCD waveforms under simulation/waveforms/, and writes reports under
# reports/regression/. Returns nonzero exit code on any compile/test failure.
# ============================================================================

$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $ProjectRoot

$Iverilog = "D:\xilix\iverilog\bin\iverilog.exe"
$Vvp      = "D:\xilix\iverilog\bin\vvp.exe"

if (-not (Test-Path $Iverilog)) { $Iverilog = "iverilog" }
if (-not (Test-Path $Vvp))      { $Vvp      = "vvp" }

$Configs = @(
    @{
        Name   = "CFG_DEFAULT"
        Params = @(
            "-Psync_fifo_tb.DATA_WIDTH=32",
            "-Psync_fifo_tb.FIFO_DEPTH=16",
            "-Psync_fifo_tb.ALMOST_FULL_THRESHOLD=14",
            "-Psync_fifo_tb.ALMOST_EMPTY_THRESHOLD=2"
        )
        Vcd    = "simulation/waveforms/sync_fifo_cfg_default.vcd"
        VvpOut = "simulation/sync_fifo_cfg_default.vvp"
    },
    @{
        Name   = "CFG_SMALL"
        Params = @(
            "-Psync_fifo_tb.DATA_WIDTH=16",
            "-Psync_fifo_tb.FIFO_DEPTH=4",
            "-Psync_fifo_tb.ALMOST_FULL_THRESHOLD=3",
            "-Psync_fifo_tb.ALMOST_EMPTY_THRESHOLD=1"
        )
        Vcd    = "simulation/waveforms/sync_fifo_cfg_small.vcd"
        VvpOut = "simulation/sync_fifo_cfg_small.vvp"
    },
    @{
        Name   = "CFG_WIDE"
        Params = @(
            "-Psync_fifo_tb.DATA_WIDTH=64",
            "-Psync_fifo_tb.FIFO_DEPTH=32",
            "-Psync_fifo_tb.ALMOST_FULL_THRESHOLD=28",
            "-Psync_fifo_tb.ALMOST_EMPTY_THRESHOLD=4"
        )
        Vcd    = "simulation/waveforms/sync_fifo_cfg_wide.vcd"
        VvpOut = "simulation/sync_fifo_cfg_wide.vvp"
    }
)

$Results    = @()
$AnyFailure = $false
$TextReport = @()
$TextReport += "STAGE 3 - PARAMETERIZED SYNCHRONOUS FIFO REGRESSION REPORT"
$TextReport += "Timestamp: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
$TextReport += "================================================================================"

foreach ($cfg in $Configs) {
    Write-Host ">>> Running $($cfg.Name) ..."
    $compileArgs = @("-g2012", "-Wall", "-o", $cfg.VvpOut) + $cfg.Params + @("rtl/fifo/sync_fifo.v", "testbench/unit/sync_fifo_tb.v")

    $ErrorActionPreference = "Continue"
    $compileOut = & $Iverilog @compileArgs 2>&1
    $compileExit = $LASTEXITCODE
    $ErrorActionPreference = "Stop"

    $compileWarnings = @($compileOut | Where-Object { $_ -match "warning:" }).Count

    $simExit = -1
    $total = 0; $passed = 0; $failed = 0; $status = "COMPILE_FAIL"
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

    $entry = [PSCustomObject]@{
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
    $Results += $entry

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

$TextReport | Set-Content -Path "reports/regression/stage3_fifo_report.txt" -Encoding UTF8

$JsonObj = [PSCustomObject]@{
    stage        = "Stage 3 - Parameterized Synchronous FIFO"
    timestamp    = (Get-Date -Format "o")
    total_tests  = $TotalAll
    total_passed = $PassedAll
    total_failed = $FailedAll
    overall      = $(if ($AnyFailure) { "FAIL" } else { "PASS" })
    configs      = $Results
}
$JsonObj | ConvertTo-Json -Depth 5 | Set-Content -Path "reports/regression/stage3_fifo_summary.json" -Encoding UTF8

if ($AnyFailure) {
    Write-Host "STAGE 3 REGRESSION: FAILED"
    exit 1
} else {
    Write-Host "STAGE 3 REGRESSION: ALL $TotalAll TESTS PASSED ACROSS $($Configs.Count) CONFIGS"
    exit 0
}
