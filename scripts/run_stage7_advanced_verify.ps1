# ============================================================================
# Stage 7 Advanced Functional Verification Runner (Windows PowerShell)
# Runs testbench/random/sram_controller_advanced_tb.v with the ACTUAL RTL
# across 3 parameter configurations and reproducible random seeds.
# Note: This script is dedicated to Stage 7 ONLY (not Stage 8 regression).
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
    "testbench/random/sram_controller_advanced_tb.v"
)

$Configs = @(
    @{
        Name   = "CFG_DEFAULT_32B_256_LAT1"
        Seed   = "0x5A170001"
        Params = @(
            "-Psram_controller_advanced_tb.DATA_WIDTH=32",
            "-Psram_controller_advanced_tb.ADDR_WIDTH=8",
            "-Psram_controller_advanced_tb.MEM_DEPTH=256",
            "-Psram_controller_advanced_tb.READ_LATENCY=1",
            "-Psram_controller_advanced_tb.FIFO_DEPTH=8",
            "-Psram_controller_advanced_tb.ARB_MODE=0",
            "-Psram_controller_advanced_tb.SEED_INIT=1511456769",
            "-Psram_controller_advanced_tb.NUM_RAND_TXNS=120"
        )
        Vcd    = "simulation/waveforms/sram_controller_adv_default.vcd"
        VvpOut = "simulation/sram_controller_adv_default.vvp"
        Log    = "reports/regression/stage7_adv_default.log"
    },
    @{
        Name   = "CFG_SMALL_16B_48_LAT2"
        Seed   = "0x5A170002"
        Params = @(
            "-Psram_controller_advanced_tb.DATA_WIDTH=16",
            "-Psram_controller_advanced_tb.ADDR_WIDTH=6",
            "-Psram_controller_advanced_tb.MEM_DEPTH=48",
            "-Psram_controller_advanced_tb.READ_LATENCY=2",
            "-Psram_controller_advanced_tb.FIFO_DEPTH=4",
            "-Psram_controller_advanced_tb.ARB_MODE=1",
            "-Psram_controller_advanced_tb.SEED_INIT=1511456770",
            "-Psram_controller_advanced_tb.NUM_RAND_TXNS=120"
        )
        Vcd    = "simulation/waveforms/sram_controller_adv_small.vcd"
        VvpOut = "simulation/sram_controller_adv_small.vvp"
        Log    = "reports/regression/stage7_adv_small.log"
    },
    @{
        Name   = "CFG_WIDE_64B_128_LAT3"
        Seed   = "0x5A170003"
        Params = @(
            "-Psram_controller_advanced_tb.DATA_WIDTH=64",
            "-Psram_controller_advanced_tb.ADDR_WIDTH=7",
            "-Psram_controller_advanced_tb.MEM_DEPTH=128",
            "-Psram_controller_advanced_tb.READ_LATENCY=3",
            "-Psram_controller_advanced_tb.FIFO_DEPTH=8",
            "-Psram_controller_advanced_tb.ARB_MODE=2",
            "-Psram_controller_advanced_tb.SEED_INIT=1511456771",
            "-Psram_controller_advanced_tb.NUM_RAND_TXNS=120"
        )
        Vcd    = "simulation/waveforms/sram_controller_adv_wide.vcd"
        VvpOut = "simulation/sram_controller_adv_wide.vvp"
        Log    = "reports/regression/stage7_adv_wide.log"
    }
)

$Results    = @()
$AnyFailure = $false
$TextReport = @()
$TextReport += "STAGE 7 - ADVANCED FUNCTIONAL VERIFICATION REPORT"
$TextReport += "Timestamp: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
$TextReport += "================================================================================"

foreach ($cfg in $Configs) {
    Write-Host ">>> Running $($cfg.Name) (seed=$($cfg.Seed)) ..."
    $compileArgs = @("-g2012", "-Wall", "-o", $cfg.VvpOut) + $cfg.Params + $RtlFiles

    $ErrorActionPreference = "Continue"
    $compileOut  = & $Iverilog @compileArgs 2>&1
    $compileExit = $LASTEXITCODE
    $ErrorActionPreference = "Stop"

    $compileWarnings = @($compileOut | Where-Object { $_ -match "warning:" }).Count
    $simExit = -1; $total = 0; $passed = 0; $failed = 0; $assertFail = 0; $status = "COMPILE_FAIL"
    $covLine = ""; $covBins = ""; $covPct = 0.0
    $simOut = @()

    if ($compileExit -eq 0) {
        $ErrorActionPreference = "Continue"
        $simOut  = & $Vvp $cfg.VvpOut "+VCD=$($cfg.Vcd)" 2>&1
        $simExit = $LASTEXITCODE
        $ErrorActionPreference = "Stop"

        $simOut | Set-Content -Path $cfg.Log -Encoding UTF8

        $summaryLine = $simOut | Where-Object { $_ -match "Total=(\d+)\s+Passed=(\d+)\s+Failed=(\d+)\s+AssertFail=(\d+)\s+\|\s+(PASS|FAIL)" } | Select-Object -Last 1
        if ($summaryLine -match "Total=(\d+)\s+Passed=(\d+)\s+Failed=(\d+)\s+AssertFail=(\d+)\s+\|\s+(PASS|FAIL)") {
            $total      = [int]$Matches[1]
            $passed     = [int]$Matches[2]
            $failed     = [int]$Matches[3]
            $assertFail = [int]$Matches[4]
            $status     = $Matches[5]
        } else {
            $status = "NO_SUMMARY"
        }

        $covLine = ($simOut | Where-Object { $_ -match "^\s*COVERAGE\s*\|" } | Select-Object -Last 1)
        if ($covLine -match "Bins=(\d+/\d+)\s+\(([0-9.]+)%\)") {
            $covBins = $Matches[1]
            $covPct  = [double]$Matches[2]
        }

        if ($simExit -ne 0 -or $failed -ne 0 -or $assertFail -ne 0 -or $status -ne "PASS") {
            $AnyFailure = $true
        }
    } else {
        $compileOut | Set-Content -Path $cfg.Log -Encoding UTF8
        $AnyFailure = $true
    }

    $vcdBytes = 0
    if (Test-Path $cfg.Vcd) { $vcdBytes = (Get-Item $cfg.Vcd).Length }

    $covDetail = @($simOut | Where-Object { $_ -match "^\s*(COV_|\[INVESTIGATION)" })

    $Results += [PSCustomObject]@{
        config           = $cfg.Name
        seed             = $cfg.Seed
        compile_exit     = $compileExit
        compile_warnings = $compileWarnings
        sim_exit         = $simExit
        total_tests      = $total
        passed           = $passed
        failed           = $failed
        assert_failed    = $assertFail
        coverage_bins    = $covBins
        coverage_pct     = $covPct
        status           = $status
        vcd_path         = $cfg.Vcd
        vcd_bytes        = $vcdBytes
        log_path         = $cfg.Log
    }

    $TextReport += "Config: $($cfg.Name) | Seed=$($cfg.Seed) | CompileExit=$compileExit Warnings=$compileWarnings | SimExit=$simExit | Total=$total Passed=$passed Failed=$failed AssertFail=$assertFail | Cov=$covBins ($covPct%) | Status=$status | VCD=$vcdBytes bytes"
    if ($compileOut) { $TextReport += "  CompileOutput: $($compileOut -join ' | ')" }
    if ($covLine)    { $TextReport += "  $covLine" }
    foreach ($line in $covDetail) { $TextReport += "  $line" }
    $simOut | Where-Object { $_ -match "ASSERT_FAIL|\[FAIL\]|FATAL:" } | Select-Object -First 15 | ForEach-Object { $TextReport += "  ErrNotice: $_" }

    Write-Host "    Status=$status | Total=$total Passed=$passed Failed=$failed AssertFail=$assertFail | Cov=$covBins ($covPct%) | Warnings=$compileWarnings | VCD=$vcdBytes bytes"
}

$TotalAll      = ($Results | Measure-Object -Property total_tests -Sum).Sum
$PassedAll     = ($Results | Measure-Object -Property passed -Sum).Sum
$FailedAll     = ($Results | Measure-Object -Property failed -Sum).Sum
$AssertFailAll = ($Results | Measure-Object -Property assert_failed -Sum).Sum

$TextReport += "================================================================================"
$TextReport += "GRAND TOTAL: Total=$TotalAll Passed=$PassedAll Failed=$FailedAll AssertFail=$AssertFailAll | Overall=$(if ($AnyFailure) {'FAIL'} else {'PASS'})"
$TextReport | Set-Content -Path "reports/regression/stage7_advanced_verification_report.txt" -Encoding UTF8

[PSCustomObject]@{
    stage          = "Stage 7 - Advanced Functional Verification"
    timestamp      = (Get-Date -Format "o")
    total_tests    = $TotalAll
    total_passed   = $PassedAll
    total_failed   = $FailedAll
    assert_failed  = $AssertFailAll
    overall        = $(if ($AnyFailure) { "FAIL" } else { "PASS" })
    configs        = $Results
} | ConvertTo-Json -Depth 5 | Set-Content -Path "reports/regression/stage7_advanced_verification_summary.json" -Encoding UTF8

if ($AnyFailure) {
    Write-Host "STAGE 7 ADVANCED VERIFICATION: FAILED"
    exit 1
} else {
    Write-Host "STAGE 7 ADVANCED VERIFICATION: ALL $TotalAll TESTS PASSED ACROSS $($Configs.Count) CONFIGS"
    exit 0
}
