$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\benchmark-metrics.ps1')

$rows = @(
    for ($i = 0; $i -lt 98; $i++) { [pscustomobject]@{ interval_us = 10000 } }
    for ($i = 0; $i -lt 2; $i++) { [pscustomobject]@{ interval_us = 20000 } }
)
$metrics = Get-Metrics $rows
if ($metrics.rendered_frames -ne 100) { throw "Frame count: $($metrics.rendered_frames)" }
if ([Math]::Abs($metrics.average_rendered_fps - 98.039) -gt 0.001) { throw "Average FPS: $($metrics.average_rendered_fps)" }
if ($metrics.low_1_percent_fps -ne 50 -or $metrics.low_0_1_percent_fps -ne 50) { throw 'Slow-frame percentile FPS mismatch.' }
if ($metrics.median_frame_ms -ne 10 -or $metrics.p99_frame_ms -ne 20 -or $metrics.max_frame_ms -ne 20) {
    throw "Frame-time percentiles mismatch: $($metrics | ConvertTo-Json -Compress)"
}

$hitches = @('prep_ms=4.00 gpu_wait_ms=1.00 pso_wait_ms=0.25', 'prep_ms=2.00 gpu_wait_ms=3.00 pso_wait_ms=0.75')
if ((Get-AverageLogField $hitches 'prep_ms') -ne 3) { throw 'CPU preparation field parser failed.' }
if ((Get-AverageLogField $hitches 'gpu_wait_ms') -ne 2) { throw 'GPU wait field parser failed.' }
if ((Get-AverageLogField $hitches 'pso_wait_ms') -ne 0.5) { throw 'PSO wait field parser failed.' }
if ($null -ne (Get-AverageLogField @() 'gpu_wait_ms')) { throw 'Missing hitch data must remain unavailable.' }
$comparison = Compare-Metrics $metrics $metrics 'synthetic-baseline.csv'
if ($comparison.average_rendered_fps_delta_percent -ne 0 -or
    $comparison.low_1_percent_fps_delta_percent -ne 0 -or
    $comparison.low_0_1_percent_fps_delta_percent -ne 0) {
    throw "Equal deterministic runs must compare at 0%: $($comparison | ConvertTo-Json -Compress)"
}

'Benchmark metric fixtures passed.'
