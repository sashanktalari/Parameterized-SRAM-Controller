# ============================================================================
# Stage 8 Master Automated Regression Script (Windows PowerShell)
# Reuses ALL existing Stage 2–7 scripts + Stage 8 Performance Analysis without
# modifying any approved RTL, testbench, or earlier stage script.
# Preserves per-stage logs & reports, measures durations, stops on failure
# by default (pass -ContinueOnError to run remaining stages anyway), and
# emits full_regression_report.txt + full_regression_summary.json.
# ============================================================================

param(
    [switch]$ContinueOnError
)

$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $ProjectRoot

$MasterStart = Get-Date

$Stages = @(
    @{ Id = "Stage2"; Name = "Parameterized SRAM Model";          Script = "scripts/run_stage2_sram.ps1";          Json = "reports/regression/stage2_sram_summary.json";                  Log = "reports/regression/full_run_stage2.log"; Seeds = @() },
    @{ Id = "Stage3"; Name = "Synchronous FIFO Architecture";     Script = "scripts/run_stage3_fifo.ps1";          Json = "reports/regression/stage3_fifo_summary.json";                  Log = "reports/regression/full_run_stage3.log"; Seeds = @() },
    @{ Id = "Stage4"; Name = "Controller FSM & Arbitration";      Script = "scripts/run_stage4_controller.ps1";    Json = "reports/regression/stage4_controller_summary.json";            Log = "reports/regression/full_run_stage4.log"; Seeds = @() },
    @{ Id = "Stage5"; Name = "Burst Transaction Engine";          Script = "scripts/run_stage5_burst.ps1";         Json = "reports/regression/stage5_burst_summary.json";                 Log = "reports/regression/full_run_stage5.log"; Seeds = @() },
    @{ Id = "Stage6"; Name = "Complete RTL Integration";          Script = "scripts/run_stage6_integration.ps1";   Json = "reports/regression/stage6_integration_summary.json";           Log = "reports/regression/full_run_stage6.log"; Seeds = @() },
    @{ Id = "Stage7"; Name = "Advanced Functional Verification";  Script = "scripts/run_stage7_advanced_verify.ps1"; Json = "reports/regression/stage7_advanced_verification_summary.json"; Log = "reports/regression/full_run_stage7.log"; Seeds = @("0x5A170001","0x5A170002","0x5A170003") },
    @{ Id = "Stage8Perf"; Name = "Performance Benchmark Suite";   Script = "scripts/run_performance_analysis.ps1"; Json = "reports/performance/performance_summary.json";                 Log = "reports/regression/full_run_perf.log";   Seeds = @() }
)

$StageResults = @()
$Skipped      = @()
$AnyFailure   = $false
$Halted       = $false

$TextReport = @()
$TextReport += "STAGE 8 - MASTER FULL REGRESSION REPORT"
$TextReport += "Project:   Advanced Parameterized SRAM Controller"
$TextReport += "Started:   $($MasterStart.ToString('yyyy-MM-dd HH:mm:ss'))"
$TextReport += "Root:      $ProjectRoot"
$TextReport += "================================================================================"

foreach ($st in $Stages) {
    if ($Halted) {
        $Skipped += [PSCustomObject]@{ stage = $st.Id; reason = "Halted due to prior stage failure" }
        $TextReport += "[$($st.Id)] $($st.Name) | SKIPPED (prior failure)"
        continue
    }

    Write-Host "================================================================================"
    Write-Host ">>> Executing $($st.Id): $($st.Name) ($($st.Script))"
    Write-Host "================================================================================"

    $stStart = Get-Date
    $ErrorActionPreference = "Continue"
    $stageOut = & powershell -ExecutionPolicy Bypass -File $st.Script 2>&1
    $exitCode = $LASTEXITCODE
    $ErrorActionPreference = "Stop"
    $stEnd = Get-Date
    $durSec = [Math]::Round(($stEnd - $stStart).TotalSeconds, 3)

    # Preserve console output to dedicated master log without overwriting stage reports
    $stageOut | Set-Content -Path $st.Log -Encoding UTF8

    $total = 0; $passed = 0; $failed = 0; $warnings = 0; $assertFail = 0
    $failedConfigs = @()
    $overallStatus = "SCRIPT_FAIL"

    if (Test-Path $st.Json) {
        try {
            $j = Get-Content -Path $st.Json -Raw | ConvertFrom-Json
            if ($null -ne $j.total_tests)  { $total  = [int]$j.total_tests }
            elseif ($null -ne $j.total_checks) { $total = [int]$j.total_checks }
            $passed = [int]$j.total_passed
            $failed = [int]$j.total_failed
            if ($null -ne $j.assert_failed) { $assertFail = [int]$j.assert_failed }
            $overallStatus = "$($j.overall)"
            foreach ($c in $j.configs) {
                $warnings += [int]$c.compile_warnings
                if ("$($c.status)" -ne "PASS") {
                    $failedConfigs += "$($c.config)"
                }
            }
        } catch {
            $overallStatus = "JSON_PARSE_FAIL"
        }
    } else {
        $overallStatus = "MISSING_REPORT"
    }

    $stagePass = ($exitCode -eq 0 -and $overallStatus -eq "PASS" -and $failed -eq 0 -and $assertFail -eq 0)
    if (-not $stagePass) {
        $AnyFailure = $true
        if (-not $ContinueOnError) { $Halted = $true }
    }

    $StageResults += [PSCustomObject]@{
        stage_id         = $st.Id
        stage_name       = $st.Name
        script           = $st.Script
        exit_code        = $exitCode
        status           = $(if ($stagePass) { "PASS" } else { "FAIL" })
        report_status    = $overallStatus
        total_checks     = $total
        passed           = $passed
        failed           = $failed
        assert_failed    = $assertFail
        compile_warnings = $warnings
        failed_configs   = $failedConfigs
        seeds            = $st.Seeds
        started          = $stStart.ToString("o")
        ended            = $stEnd.ToString("o")
        duration_sec     = $durSec
        json_report      = $st.Json
        console_log      = $st.Log
    }

    $TextReport += ("[{0,-10}] {1,-32} | Exit={2} | Status={3} | Total={4,4} Passed={5,4} Failed={6} AssertFail={7} Warn={8} | Dur={9:F3}s" -f `
        $st.Id, $st.Name, $exitCode, $(if ($stagePass) { "PASS" } else { "FAIL" }), $total, $passed, $failed, $assertFail, $warnings, $durSec)
    if ($st.Seeds.Count -gt 0) {
        $TextReport += "    Seeds: $($st.Seeds -join ', ')"
    }
    if ($failedConfigs.Count -gt 0) {
        $TextReport += "    Failed Configs: $($failedConfigs -join ', ')"
    }
    $errLines = @($stageOut | Where-Object { $_ -match "FATAL:|COMPILE_FAIL|SCRIPT_FAIL|error:" })
    foreach ($el in $errLines) {
        $TextReport += "    Error: $el"
    }
}

$MasterEnd = Get-Date
$TotalDur  = [Math]::Round(($MasterEnd - $MasterStart).TotalSeconds, 3)

$GrandTotal  = ($StageResults | Measure-Object -Property total_checks -Sum).Sum
$GrandPassed = ($StageResults | Measure-Object -Property passed -Sum).Sum
$GrandFailed = ($StageResults | Measure-Object -Property failed -Sum).Sum
$GrandAssert = ($StageResults | Measure-Object -Property assert_failed -Sum).Sum
$GrandWarn   = ($StageResults | Measure-Object -Property compile_warnings -Sum).Sum

$TextReport += "================================================================================"
$TextReport += "GRAND TOTAL: Total=$GrandTotal Passed=$GrandPassed Failed=$GrandFailed AssertFail=$GrandAssert Warnings=$GrandWarn | Skipped=$($Skipped.Count) | Duration=${TotalDur}s | Overall=$(if ($AnyFailure) {'FAIL'} else {'PASS'})"
$TextReport += "Finished:  $($MasterEnd.ToString('yyyy-MM-dd HH:mm:ss'))"
$TextReport | Set-Content -Path "reports/regression/full_regression_report.txt" -Encoding UTF8

[PSCustomObject]@{
    project          = "Advanced Parameterized SRAM Controller"
    stage            = "Stage 8 - Master Automated Full Regression"
    started          = $MasterStart.ToString("o")
    ended            = $MasterEnd.ToString("o")
    duration_sec     = $TotalDur
    total_checks     = $GrandTotal
    total_passed     = $GrandPassed
    total_failed     = $GrandFailed
    assert_failed    = $GrandAssert
    compile_warnings = $GrandWarn
    skipped_count    = $Skipped.Count
    skipped_stages   = $Skipped
    overall          = $(if ($AnyFailure) { "FAIL" } else { "PASS" })
    stages           = $StageResults
} | ConvertTo-Json -Depth 6 | Set-Content -Path "reports/regression/full_regression_summary.json" -Encoding UTF8

Write-Host ""
Write-Host "================================================================================"
Write-Host "MASTER REGRESSION: Total=$GrandTotal Passed=$GrandPassed Failed=$GrandFailed AssertFail=$GrandAssert Warnings=$GrandWarn | Skipped=$($Skipped.Count) | ${TotalDur}s | $(if ($AnyFailure) {'FAIL'} else {'PASS'})"
Write-Host "================================================================================"

if ($AnyFailure) { exit 1 } else { exit 0 }
