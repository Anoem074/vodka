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
if ($metrics.frames_over_16_67ms -ne 2 -or $metrics.frames_over_33_33ms -ne 0 -or $metrics.p95_frame_ms -ne 10) {
    throw "Stutter and p95 metrics mismatch: $($metrics | ConvertTo-Json -Compress)"
}

$hitches = @('prep_ms=4.00 gpu_wait_ms=1.00 pso_wait_ms=0.25', 'prep_ms=2.00 gpu_wait_ms=3.00 pso_wait_ms=0.75')
if ((Get-AverageLogField $hitches 'prep_ms') -ne 3) { throw 'CPU preparation field parser failed.' }
if ((Get-AverageLogField $hitches 'gpu_wait_ms') -ne 2) { throw 'GPU wait field parser failed.' }
if ((Get-AverageLogField $hitches 'pso_wait_ms') -ne 0.5) { throw 'PSO wait field parser failed.' }
if ($null -ne (Get-AverageLogField @() 'gpu_wait_ms')) { throw 'Missing hitch data must remain unavailable.' }
$comparison = Compare-Metrics $metrics $metrics 'synthetic-baseline.csv'
if ($comparison.average_rendered_fps_delta_percent -ne 0 -or
    $comparison.p99_frame_ms_delta_percent -ne 0 -or
    $comparison.frames_over_16_67ms_delta -ne 0 -or
    $comparison.low_1_percent_fps_delta_percent -ne 0 -or
    $comparison.low_0_1_percent_fps_delta_percent -ne 0) {
    throw "Equal deterministic runs must compare at 0%: $($comparison | ConvertTo-Json -Compress)"
}

$dimensions = Get-ObservedDimensions @'
INFO swap chain: created output buffers width=1920 height=1080 format=28
DEBUG upscaler: the title's first upscaler dispatch render=1920x1072 upscale=1920x1080
'@
if ($dimensions.output_resolution -ne '1920x1080' -or $dimensions.external_upscaler_input_resolution -ne '1920x1072') {
    throw "Observed resolution parser mismatch: $($dimensions | ConvertTo-Json -Compress)"
}
$unknownDimensions = Get-ObservedDimensions 'Game Default TAAU'
if ($null -ne $unknownDimensions.external_upscaler_input_resolution -or $unknownDimensions.internal_render_resolution_status -notmatch 'cannot be inferred') {
    throw 'Do not infer title-owned TAAU dimensions without an observed dispatch.'
}

'Benchmark metric fixtures passed.'
