# ============================================================================
# Stage 2 Automated SRAM Model Verification Script (Windows PowerShell)
# Runs 4 distinct parameter configurations using Icarus Verilog 12.0,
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
        Name    = "CFG_DEFAULT"
        Params  = @("-Psram_model_tb.DATA_WIDTH=32", "-Psram_model_tb.ADDR_WIDTH=8", "-Psram_model_tb.MEM_DEPTH=256", "-Psram_model_tb.READ_LATENCY=1")
        Vcd     = "simulation/waveforms/sram_model_cfg_default.vcd"
        VvpOut  = "simulation/sram_model_cfg_default.vvp"
    },
    @{
        Name    = "CFG_SMALL_NONPOW2_LAT2"
        Params  = @("-Psram_model_tb.DATA_WIDTH=16", "-Psram_model_tb.ADDR_WIDTH=6", "-Psram_model_tb.MEM_DEPTH=50", "-Psram_model_tb.READ_LATENCY=2")
        Vcd     = "simulation/waveforms/sram_model_cfg_small_lat2.vcd"
        VvpOut  = "simulation/sram_model_cfg_small_lat2.vvp"
    },
    @{
        Name    = "CFG_WIDE_LAT3"
        Params  = @("-Psram_model_tb.DATA_WIDTH=64", "-Psram_model_tb.ADDR_WIDTH=7", "-Psram_model_tb.MEM_DEPTH=128", "-Psram_model_tb.READ_LATENCY=3")
        Vcd     = "simulation/waveforms/sram_model_cfg_wide_lat3.vcd"
        VvpOut  = "simulation/sram_model_cfg_wide_lat3.vvp"
    },
    @{
        Name    = "CFG_INIT_HEX"
        Params  = @("-Psram_model_tb.DATA_WIDTH=32", "-Psram_model_tb.ADDR_WIDTH=4", "-Psram_model_tb.MEM_DEPTH=16", "-Psram_model_tb.READ_LATENCY=1", "-Psram_model_tb.TEST_INIT_HEX=1")
        Vcd     = "simulation/waveforms/sram_model_cfg_init_hex.vcd"
        VvpOut  = "simulation/sram_model_cfg_init_hex.vvp"
    }
)

$Results = @()
$AnyFailure = $false
$TextReport = @()
$TextReport += "STAGE 2 - PARAMETERIZED SRAM MODEL REGRESSION REPORT"
$TextReport += "Timestamp: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
$TextReport += "================================================================================"

foreach ($cfg in $Configs) {
    Write-Host ">>> Running $($cfg.Name) ..."
    $compileArgs = @("-g2012", "-Wall", "-o", $cfg.VvpOut) + $cfg.Params + @("rtl/memory/sram_model.v", "testbench/unit/sram_model_tb.v")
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
    $simOut | Where-Object { $_ -match "WARNING:|FAIL" } | ForEach-Object { $TextReport += "  SimNotice: $_" }

    Write-Host "    Status=$status | Total=$total Passed=$passed Failed=$failed | Warnings=$compileWarnings | VCD=$vcdBytes bytes"
}

$TotalAll  = ($Results | Measure-Object -Property total_tests -Sum).Sum
$PassedAll = ($Results | Measure-Object -Property passed -Sum).Sum
$FailedAll = ($Results | Measure-Object -Property failed -Sum).Sum

$TextReport += "================================================================================"
$TextReport += "GRAND TOTAL: Total=$TotalAll Passed=$PassedAll Failed=$FailedAll | Overall=$(if ($AnyFailure) {'FAIL'} else {'PASS'})"

$TextReport | Set-Content -Path "reports/regression/stage2_sram_report.txt" -Encoding UTF8

$JsonObj = [PSCustomObject]@{
    stage        = "Stage 2 - Parameterized SRAM Memory Model"
    timestamp    = (Get-Date -Format "o")
    total_tests  = $TotalAll
    total_passed = $PassedAll
    total_failed = $FailedAll
    overall      = $(if ($AnyFailure) { "FAIL" } else { "PASS" })
    configs      = $Results
}
$JsonObj | ConvertTo-Json -Depth 5 | Set-Content -Path "reports/regression/stage2_sram_summary.json" -Encoding UTF8

if ($AnyFailure) {
    Write-Host "STAGE 2 REGRESSION: FAILED"
    exit 1
} else {
    Write-Host "STAGE 2 REGRESSION: ALL $TotalAll TESTS PASSED ACROSS $($Configs.Count) CONFIGS"
    exit 0
}
