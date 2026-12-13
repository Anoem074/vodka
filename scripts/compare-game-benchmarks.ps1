<##
.SYNOPSIS
Compare repeated VODKA gameplay captures at the independent-run level.
.DESCRIPTION
Each positional baseline/candidate CSV pair is one matched run from the same
scene/settings/runtime/cache condition. Per-frame samples are never treated
as independent observations for significance. A matched manifest is required
and must identify all parity fields before the report can claim significance.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string[]] $BaselineCsv,
    [Parameter(Mandatory)] [string[]] $CandidateCsv,
    [Parameter(Mandatory)] [string] $ParityManifest,
    [string] $OutputJson = (Join-Path $PWD 'benchmark-comparison.json'),
    [ValidateRange(1000, 100000)] [int] $BootstrapIterations = 10000,
    [int] $Seed = 5800
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'benchmark-metrics.ps1')

if ($BaselineCsv.Count -ne $CandidateCsv.Count) { throw 'Baseline and candidate must have the same number of matched runs.' }
if ($BaselineCsv.Count -lt 3) { throw 'At least three matched runs are required; fewer runs are descriptive only.' }
$manifestPath = (Resolve-Path -LiteralPath $ParityManifest).Path
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
foreach ($key in @('scene', 'settings_fingerprint', 'runtime_version', 'cache_condition')) {
    if (-not $manifest.$key) { throw "Parity manifest must specify '$key'." }
}

$baseline = for ($i = 0; $i -lt $BaselineCsv.Count; $i++) {
    $rows = @(Import-Csv -LiteralPath $BaselineCsv[$i])
    Get-Metrics $rows
}
$candidate = for ($i = 0; $i -lt $CandidateCsv.Count; $i++) {
    $rows = @(Import-Csv -LiteralPath $CandidateCsv[$i])
    Get-Metrics $rows
}

function Get-Mean([double[]] $Values) { ($Values | Measure-Object -Average).Average }
function Get-Bootstrap([double[]] $Deltas, [int] $Iterations, [System.Random] $Random) {
    $replicates = [double[]]::new($Iterations)
    for ($r = 0; $r -lt $Iterations; $r++) {
        $sum = 0.0
        for ($i = 0; $i -lt $Deltas.Count; $i++) { $sum += $Deltas[$Random.Next($Deltas.Count)] }
        $replicates[$r] = $sum / $Deltas.Count
    }
    $ordered = @($replicates | Sort-Object)
    $mean = Get-Mean $Deltas
    $low = $ordered[[int][Math]::Floor(0.025 * ($Iterations - 1))]
    $high = $ordered[[int][Math]::Floor(0.975 * ($Iterations - 1))]
    $status = if ($low -gt 0 -or $high -lt 0) { 'interval excludes zero' } else { 'inconclusive: interval includes zero' }
    [ordered]@{ mean_delta = [Math]::Round($mean, 4); ci95_low = [Math]::Round($low, 4); ci95_high = [Math]::Round($high, 4); status = $status }
}

$rng = [System.Random]::new($Seed)
$fpsDeltas = [double[]]::new($baseline.Count)
$p99Deltas = [double[]]::new($baseline.Count)
$low1Deltas = [double[]]::new($baseline.Count)
$low01Deltas = [double[]]::new($baseline.Count)
$baselineP99 = [double[]]::new($baseline.Count)
$candidateP99 = [double[]]::new($baseline.Count)
$baselineHitches = [double[]]::new($baseline.Count)
$candidateHitches = [double[]]::new($baseline.Count)
$regressions = 0
for ($i = 0; $i -lt $baseline.Count; $i++) {
    $fpsDeltas[$i] = 100.0 * ($candidate[$i].average_rendered_fps / $baseline[$i].average_rendered_fps - 1.0)
    $p99Deltas[$i] = $candidate[$i].p99_frame_ms - $baseline[$i].p99_frame_ms
    $low1Deltas[$i] = $candidate[$i].low_1_percent_fps - $baseline[$i].low_1_percent_fps
    $low01Deltas[$i] = $candidate[$i].low_0_1_percent_fps - $baseline[$i].low_0_1_percent_fps
    $baselineP99[$i] = $baseline[$i].p99_frame_ms
    $candidateP99[$i] = $candidate[$i].p99_frame_ms
    $baselineHitches[$i] = $baseline[$i].frames_over_16_67ms
    $candidateHitches[$i] = $candidate[$i].frames_over_16_67ms
    if ($fpsDeltas[$i] -lt 0 -or $p99Deltas[$i] -gt 0 -or $low1Deltas[$i] -lt 0) { $regressions++ }
}

$comparison = [ordered]@{
    independent_matched_runs = $baseline.Count
    bootstrap_iterations = $BootstrapIterations
    seed = $Seed
    parity = $manifest
    interpretation = 'Bootstrap resamples matched runs; frames within a run are not independent samples. This measures rendered-present performance, not generated display FPS.'
    average_rendered_fps_gain_percent = Get-Bootstrap $fpsDeltas $BootstrapIterations $rng
    p99_frame_time_delta_ms = Get-Bootstrap $p99Deltas $BootstrapIterations $rng
    low_1_percent_fps_delta = Get-Bootstrap $low1Deltas $BootstrapIterations $rng
    low_0_1_percent_fps_delta = Get-Bootstrap $low01Deltas $BootstrapIterations $rng
    mean_p99_frame_time_ms = @{ baseline = [Math]::Round((Get-Mean $baselineP99), 4); candidate = [Math]::Round((Get-Mean $candidateP99), 4) }
    mean_frames_over_16_67ms = @{ baseline = [Math]::Round((Get-Mean $baselineHitches), 2); candidate = [Math]::Round((Get-Mean $candidateHitches), 2) }
    matched_runs_with_regression = $regressions
    per_run = @(for ($i = 0; $i -lt $baseline.Count; $i++) {
        [ordered]@{ run = $i + 1; baseline = $baseline[$i]; candidate = $candidate[$i]; fps_gain_percent = [Math]::Round($fpsDeltas[$i], 2); p99_delta_ms = [Math]::Round($p99Deltas[$i], 4) }
    })
}
$comparison | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $OutputJson -Encoding utf8
Write-Host "Repeated comparison: $($comparison.average_rendered_fps_gain_percent.status)"
Write-Host "Average rendered FPS gain: $($comparison.average_rendered_fps_gain_percent | ConvertTo-Json -Compress)"
Write-Host "P99 frametime delta (negative is better): $($comparison.p99_frame_time_delta_ms | ConvertTo-Json -Compress)"
Write-Host "Runs with an FPS, P99 or 1% low regression: $regressions / $($baseline.Count)"
Write-Host "Report: $OutputJson"
