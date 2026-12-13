function Get-Metrics([object[]] $Rows) {
    $times = @($Rows | ForEach-Object { [double]$_.interval_us } | Where-Object { $_ -gt 0 })
    if ($times.Count -eq 0) { throw 'The selected interval contains no valid rendered presents.' }
    $sorted = @($times | Sort-Object)
    $total = ($times | Measure-Object -Sum).Sum
    $slowCount1 = [Math]::Max(1, [Math]::Ceiling($times.Count * 0.01))
    $slowCount01 = [Math]::Max(1, [Math]::Ceiling($times.Count * 0.001))
    $slow1 = ($sorted | Select-Object -Last $slowCount1 | Measure-Object -Average).Average
    $slow01 = ($sorted | Select-Object -Last $slowCount01 | Measure-Object -Average).Average
    $hitch16 = @($times | Where-Object { $_ -ge 16667 }).Count
    $hitch33 = @($times | Where-Object { $_ -ge 33333 }).Count
    $mean = $total / $times.Count
    $variance = ($times | ForEach-Object { ($_ - $mean) * ($_ - $mean) } | Measure-Object -Sum).Sum / $times.Count
    [pscustomobject]@{
        rendered_frames = $times.Count
        average_rendered_fps = [Math]::Round($times.Count * 1000000.0 / $total, 3)
        low_1_percent_fps = [Math]::Round(1000000.0 / $slow1, 3)
        low_0_1_percent_fps = [Math]::Round(1000000.0 / $slow01, 3)
        median_frame_ms = [Math]::Round($sorted[[int][Math]::Floor(($sorted.Count - 1) * 0.5)] / 1000.0, 4)
        p95_frame_ms = [Math]::Round($sorted[[int][Math]::Floor(($sorted.Count - 1) * 0.95)] / 1000.0, 4)
        p99_frame_ms = [Math]::Round($sorted[[int][Math]::Floor(($sorted.Count - 1) * 0.99)] / 1000.0, 4)
        max_frame_ms = [Math]::Round($sorted[-1] / 1000.0, 4)
        frames_over_16_67ms = $hitch16
        frames_over_33_33ms = $hitch33
        frame_time_cv_percent = [Math]::Round(100.0 * [Math]::Sqrt($variance) / $mean, 2)
    }
}

function Get-AverageLogField([string[]] $Lines, [string] $Field) {
    $values = foreach ($line in $Lines) {
        $match = [regex]::Match($line, "\b$([regex]::Escape($Field))=([0-9]+(?:\.[0-9]+)?)")
        if ($match.Success) { [double]$match.Groups[1].Value }
    }
    if (@($values).Count) { return [double](($values | Measure-Object -Average).Average) }
    return $null
}

function Get-ObservedDimensions([string] $Log) {
    $output = $null
    $outputMatches = [regex]::Matches($Log, 'swap chain: (?:created output buffers|buffers made again for another size or format).*?width=(\d+).*?height=(\d+)')
    if ($outputMatches.Count -gt 0) {
        $outputMatch = $outputMatches[$outputMatches.Count - 1]
        $output = "$($outputMatch.Groups[1].Value)x$($outputMatch.Groups[2].Value)"
    }
    $input = $null
    $dispatchMatch = [regex]::Match($Log, "upscaler: the title's first upscaler dispatch.*?render=(\d+)x(\d+).*?upscale=(\d+)x(\d+)")
    if ($dispatchMatch.Success) {
        $input = "$($dispatchMatch.Groups[1].Value)x$($dispatchMatch.Groups[2].Value)"
        $output = "$($dispatchMatch.Groups[3].Value)x$($dispatchMatch.Groups[4].Value)"
    }
    [pscustomobject]@{
        output_resolution = $output
        external_upscaler_input_resolution = $input
        internal_render_resolution_status = if ($input) { 'observed at external upscaler dispatch' } else { 'not exposed by this capture; title-owned TAAU cannot be inferred' }
        output_resolution_status = if ($output) { 'observed from swap-chain or dispatch log' } else { 'not observed' }
    }
}

function Compare-Metrics($Baseline, $Candidate, [string] $BaselineCsv) {
    [ordered]@{
        baseline_csv = $BaselineCsv
        baseline = $Baseline
        candidate = $Candidate
        average_rendered_fps_delta_percent = [Math]::Round(100.0 * ($Candidate.average_rendered_fps / $Baseline.average_rendered_fps - 1.0), 2)
        median_frame_ms_delta_percent = [Math]::Round(100.0 * ($Candidate.median_frame_ms / $Baseline.median_frame_ms - 1.0), 2)
        p99_frame_ms_delta_percent = [Math]::Round(100.0 * ($Candidate.p99_frame_ms / $Baseline.p99_frame_ms - 1.0), 2)
        low_1_percent_fps_delta_percent = [Math]::Round(100.0 * ($Candidate.low_1_percent_fps / $Baseline.low_1_percent_fps - 1.0), 2)
        low_0_1_percent_fps_delta_percent = [Math]::Round(100.0 * ($Candidate.low_0_1_percent_fps / $Baseline.low_0_1_percent_fps - 1.0), 2)
        frames_over_16_67ms_delta = $Candidate.frames_over_16_67ms - $Baseline.frames_over_16_67ms
        frames_over_33_33ms_delta = $Candidate.frames_over_33_33ms - $Baseline.frames_over_33_33ms
    }
}
