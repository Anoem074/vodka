$ErrorActionPreference = 'Stop'
$temp = Join-Path ([System.IO.Path]::GetTempPath()) ('vodka-bench-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
$baseline = @()
$candidate = @()
for ($run = 0; $run -lt 3; $run++) {
    $base = Join-Path $temp "baseline-$run.csv"
    $cand = Join-Path $temp "candidate-$run.csv"
    1..100 | ForEach-Object { [pscustomobject]@{ elapsed_us = $_ * 10000; interval_us = 10000 + ($run * 100); rendered_fps = 0 } } | Export-Csv -NoTypeInformation -Path $base
    1..100 | ForEach-Object { [pscustomobject]@{ elapsed_us = $_ * 9500; interval_us = 9500 + ($run * 100); rendered_fps = 0 } } | Export-Csv -NoTypeInformation -Path $cand
    $baseline += $base
    $candidate += $cand
}
$manifest = Join-Path $temp 'parity.json'
@{ scene = 'synthetic fixture'; settings_fingerprint = 'fixture-v1'; runtime_version = 'fixture'; cache_condition = 'warm' } | ConvertTo-Json | Set-Content -LiteralPath $manifest
$report = Join-Path $temp 'report.json'
& (Join-Path $PSScriptRoot '..\compare-game-benchmarks.ps1') -BaselineCsv $baseline -CandidateCsv $candidate -ParityManifest $manifest -OutputJson $report -BootstrapIterations 1000
$parsed = Get-Content -LiteralPath $report -Raw | ConvertFrom-Json
if ($parsed.independent_matched_runs -ne 3) { throw 'Comparison did not use three independent run pairs.' }
if ($parsed.average_rendered_fps_gain_percent.mean_delta -le 0) { throw 'Synthetic faster candidate should have positive FPS gain.' }
if ($parsed.p99_frame_time_delta_ms.mean_delta -ge 0) { throw 'Synthetic candidate should reduce P99 frame time.' }
if ($parsed.matched_runs_with_regression -ne 0) { throw 'Synthetic fixture should contain no per-run regressions.' }
Write-Host 'Repeated benchmark comparison fixtures passed.'
