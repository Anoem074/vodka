function Get-Metrics([object[]] $Rows) {
    $times = @($Rows | ForEach-Object { [double]$_.interval_us } | Where-Object { $_ -gt 0 })
    if ($times.Count -eq 0) { throw 'The selected interval contains no valid rendered presents.' }
    $sorted = @($times | Sort-Object)
    $total = ($times | Measure-Object -Sum).Sum
    $slowCount1 = [Math]::Max(1, [Math]::Ceiling($times.Count * 0.01))
    $slowCount01 = [Math]::Max(1, [Math]::Ceiling($times.Count * 0.001))
    $slow1 = ($sorted | Select-Object -Last $slowCount1 | Measure-Object -Average).Average
    $slow01 = ($sorted | Select-Object -Last $slowCount01 | Measure-Object -Average).Average
    [pscustomobject]@{
        rendered_frames = $times.Count
        average_rendered_fps = [Math]::Round($times.Count * 1000000.0 / $total, 3)
        low_1_percent_fps = [Math]::Round(1000000.0 / $slow1, 3)
        low_0_1_percent_fps = [Math]::Round(1000000.0 / $slow01, 3)
        median_frame_ms = [Math]::Round($sorted[[int][Math]::Floor(($sorted.Count - 1) * 0.5)] / 1000.0, 4)
        p99_frame_ms = [Math]::Round($sorted[[int][Math]::Floor(($sorted.Count - 1) * 0.99)] / 1000.0, 4)
        max_frame_ms = [Math]::Round($sorted[-1] / 1000.0, 4)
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

function Compare-Metrics($Baseline, $Candidate, [string] $BaselineCsv) {
    [ordered]@{
        baseline_csv = $BaselineCsv
        baseline = $Baseline
        candidate = $Candidate
        average_rendered_fps_delta_percent = [Math]::Round(100.0 * ($Candidate.average_rendered_fps / $Baseline.average_rendered_fps - 1.0), 2)
        low_1_percent_fps_delta_percent = [Math]::Round(100.0 * ($Candidate.low_1_percent_fps / $Baseline.low_1_percent_fps - 1.0), 2)
        low_0_1_percent_fps_delta_percent = [Math]::Round(100.0 * ($Candidate.low_0_1_percent_fps / $Baseline.low_0_1_percent_fps - 1.0), 2)
    }
}
