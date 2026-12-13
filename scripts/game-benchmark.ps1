<##
.SYNOPSIS
Captures raw VODKA rendered-present intervals for a repeatable gameplay run.
.DESCRIPTION
Starts the supplied executable and arguments with LARP_FRAME_CSV enabled,
waits for the user to reach a repeatable scene, applies a warmup, captures a
fixed-duration sample, then waits for the user to close the game normally.
The CSV measures intervals between VODKA's rendered presents, not generated
display frames. CPU/GPU, shader/cache and VRAM diagnostics remain in stdout.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Executable,
    [string[]] $Arguments = @(),
    [ValidateRange(0, 3600)] [int] $WarmupSeconds = 30,
    [ValidateRange(1, 3600)] [int] $DurationSeconds = 120,
    [string] $OutputDirectory = (Join-Path $PWD 'benchmark-results'),
    [string] $Label = 'candidate',
    [string] $BaselineCsv
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'benchmark-metrics.ps1')

function Quote-WindowsArgument([string] $Value) {
    if ($Value.Length -gt 0 -and $Value -notmatch '[\s"]') { return $Value }
    $escaped = [System.Text.StringBuilder]::new()
    [void] $escaped.Append('"')
    $slashes = 0
    foreach ($character in $Value.ToCharArray()) {
        if ($character -eq '\') { $slashes++; continue }
        if ($character -eq '"') {
            [void] $escaped.Append(('\' * (2 * $slashes + 1)))
            [void] $escaped.Append('"')
            $slashes = 0
            continue
        }
        if ($slashes -gt 0) { [void] $escaped.Append(('\' * $slashes)); $slashes = 0 }
        [void] $escaped.Append($character)
    }
    if ($slashes -gt 0) { [void] $escaped.Append(('\' * (2 * $slashes))) }
    [void] $escaped.Append('"')
    return $escaped.ToString()
}

$exePath = (Resolve-Path -LiteralPath $Executable).Path
if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) { throw "Executable not found: $Executable" }
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$base = Join-Path (Resolve-Path -LiteralPath $OutputDirectory).Path "$Label-$stamp"
$csv = "$base-frames.csv"
$stdout = "$base-stdout.log"
$stderr = "$base-stderr.log"
$summaryPath = "$base-summary.json"

$oldFrameCsv = $env:LARP_FRAME_CSV
$env:LARP_FRAME_CSV = $csv
try {
    $argumentLine = ($Arguments | ForEach-Object { Quote-WindowsArgument ([string]$_) }) -join ' '
    $process = Start-Process -FilePath $exePath -ArgumentList $argumentLine -PassThru `
        -RedirectStandardOutput $stdout -RedirectStandardError $stderr -WorkingDirectory (Split-Path -Parent $exePath)
} finally {
    if ($null -eq $oldFrameCsv) { Remove-Item Env:LARP_FRAME_CSV -ErrorAction SilentlyContinue }
    else { $env:LARP_FRAME_CSV = $oldFrameCsv }
}

Write-Host "Started PID $($process.Id). Load the repeatable 1080p scene with XeSS/FG settings recorded in your notes."
[void](Read-Host 'When the scene is ready and stable, press Enter to begin warmup')
if ($WarmupSeconds -gt 0) {
    Write-Host "Warmup: $WarmupSeconds seconds"
    Start-Sleep -Seconds $WarmupSeconds
}
$csvOrigin = Get-Item -LiteralPath $csv -ErrorAction Stop
$originOffsetUs = [long](($csvOrigin.CreationTimeUtc - $process.StartTime.ToUniversalTime()).TotalMilliseconds * 1000)
$startUs = [long](([DateTimeOffset]::UtcNow - $process.StartTime.ToUniversalTime()).TotalMilliseconds * 1000) - $originOffsetUs
Write-Host "Capture: $DurationSeconds seconds"
Start-Sleep -Seconds $DurationSeconds
$endUs = [long](([DateTimeOffset]::UtcNow - $process.StartTime.ToUniversalTime()).TotalMilliseconds * 1000) - $originOffsetUs
Write-Host 'Capture complete. Close VODKA/game normally, then press Enter.'
[void](Read-Host)
if (-not $process.HasExited) { $process.WaitForExit() }

if (-not (Test-Path -LiteralPath $csv)) { throw "Renderer did not create frame CSV: $csv. Check $stderr and renderer logs." }
$sample = @(Import-Csv -LiteralPath $csv | Where-Object { [long]$_.elapsed_us -ge $startUs -and [long]$_.elapsed_us -le $endUs })
$metrics = Get-Metrics $sample
$sampleCsv = "$base-sample.csv"
$sample | Export-Csv -LiteralPath $sampleCsv -NoTypeInformation -Encoding utf8
$log = if (Test-Path -LiteralPath $stdout) { Get-Content -LiteralPath $stdout -Raw } else { '' }
$dimensions = Get-ObservedDimensions $log
$hitchLines = @($log -split "`r?`n" | Where-Object { $_ -match 'hitch: frame interval exceeded threshold' })
$avgPrepMs = Get-AverageLogField $hitchLines 'prep_ms'
$avgGpuWaitMs = Get-AverageLogField $hitchLines 'gpu_wait_ms'
$avgPsoWaitMs = Get-AverageLogField $hitchLines 'pso_wait_ms'
$prepScore = if ($null -eq $avgPrepMs) { 0.0 } else { $avgPrepMs }
$gpuWaitScore = if ($null -eq $avgGpuWaitMs) { 0.0 } else { $avgGpuWaitMs }
$bottlenecks = [System.Collections.Generic.List[string]]::new()
if ($prepScore -gt 0.5 -and $prepScore -gt $gpuWaitScore) {
    $bottlenecks.Add('CPU submission/preparation dominates recorded hitch components')
}
if ($gpuWaitScore -gt 0.5 -and $gpuWaitScore -ge $prepScore) {
    $bottlenecks.Add('GPU queue/wait dominates recorded hitch components; this alone does not prove shader execution is GPU-bound')
}
if ($null -ne $avgPsoWaitMs -and $avgPsoWaitMs -gt 0.5) {
    $bottlenecks.Add('PSO creation/wait contributed to recorded hitches')
}
if ($log -match 'shader cache: translated and cached|host pipelines: all made|pipeline.*(?:miss|making)') {
    $bottlenecks.Add('Shader translation or pipeline creation activity appears in logs; compare cold and warm runs')
}
if ($log -match 'video memory as the system counts it|memory budget.*(?:low|near)|VRAM.*(?:pressure|budget)') {
    $bottlenecks.Add('Memory-budget diagnostics appear in logs; inspect local and shared DXGI budget values')
}
if ($bottlenecks.Count -eq 0) {
    $bottlenecks.Add('No cause could be classified from available log markers; add supported profiling counters before tuning')
}
$comparison = $null
if ($BaselineCsv) {
    $baselineRows = @(Import-Csv -LiteralPath $BaselineCsv)
    $baseline = Get-Metrics $baselineRows
    $comparison = Compare-Metrics $baseline $metrics (Resolve-Path -LiteralPath $BaselineCsv).Path
}
$summary = [ordered]@{
    label = $Label
    executable = $exePath
    arguments = $Arguments
    captured_at = [DateTimeOffset]::Now.ToString('o')
    warmup_seconds = $WarmupSeconds
    duration_seconds = $DurationSeconds
    sample_start_elapsed_us = $startUs
    sample_end_elapsed_us = $endUs
    rendered = $metrics
    observed_dimensions = $dimensions
    runtime = @{ executable_file_version = (Get-Item -LiteralPath $exePath).VersionInfo.FileVersion; executable_product_version = (Get-Item -LiteralPath $exePath).VersionInfo.ProductVersion }
    capture_overhead = @{ frame_csv_enabled = $true; gpu_timing_enabled = (-not [string]::IsNullOrWhiteSpace($env:LARP_GPU_TIMING)); note = 'Frame CSV uses buffered writes and periodic flushes. GPU timing is invasive and disables submit-ahead; do not compare a timing-instrumented run to an uninstrumented performance run.' }
    comparison = $comparison
    displayed_fps = 'not measured by present-interval CSV; use supported Intel/XeSS/PresentMon diagnostics'
    session_hitch_count = $hitchLines.Count
    session_hitch_component_averages_ms = @{ cpu_prep = $avgPrepMs; gpu_wait = $avgGpuWaitMs; pso_wait = $avgPsoWaitMs }
    session_bottleneck_indicators = @($bottlenecks)
    raw_frames = $sampleCsv
    full_session_frames = $csv
    logs = @{ stdout = $stdout; stderr = $stderr }
}
$summary | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $summaryPath -Encoding utf8
Write-Host "Rendered-present results: $($metrics | ConvertTo-Json -Compress)"
Write-Host "Raw frames: $csv"
Write-Host "Full logs: $stdout ; $stderr"
Write-Host "Summary: $summaryPath"

if ($BaselineCsv) {
    Write-Host "Baseline/candidate comparison: $($comparison | ConvertTo-Json -Depth 4 -Compress)"
    Write-Warning 'Pass a prior *-sample.csv captured in the same scene/settings/cache state. This is rendered-present FPS, not generated/displayed FPS.'
}
