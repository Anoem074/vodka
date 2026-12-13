[CmdletBinding()]
param(
    [string]$Dxc = $env:DXC,
    [string]$BuildDirectory = (Join-Path $PSScriptRoot '..\..\target\intel-arc-validation\microbench'),
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\..\target\intel-arc-validation\wave-bench'),
    [ValidateRange(1, 20)][int]$Repetitions = 5
)
$ErrorActionPreference = 'Stop'
if (-not $Dxc) {
    $Dxc = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'x64\dxc.exe' } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}
if (-not $Dxc -or -not (Test-Path -LiteralPath $Dxc -PathType Leaf)) { throw 'DXC not found; set -Dxc or DXC.' }
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$shader = Join-Path $PSScriptRoot 'wave_workload.hlsl'
foreach ($wave in @(16, 32)) {
    $out = Join-Path $OutputDirectory "wave$wave.dxil"
    & $Dxc -nologo -T cs_6_6 -E main -HV 2021 -O3 -D "WAVE_SIZE=$wave" $shader -Fo $out
    if ($LASTEXITCODE -ne 0) { throw "DXC failed compiling wave$wave shader (exit $LASTEXITCODE)." }
}
$exe = Join-Path ([IO.Path]::GetFullPath($BuildDirectory)) 'Release\vodka_d3d12_arc_microbench.exe'
if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw "Microbenchmark executable not found: $exe. Build scripts/d3d12-microbench first." }
$runs = [Collections.Generic.List[object]]::new()
$rawPath = Join-Path $OutputDirectory 'raw-runs.txt'
if (Test-Path -LiteralPath $rawPath) { Remove-Item -LiteralPath $rawPath }
for ($rep = 1; $rep -le $Repetitions; $rep++) {
    $output = @(& $exe --wave-shaders (Join-Path $OutputDirectory 'wave16.dxil') (Join-Path $OutputDirectory 'wave32.dxil') 2>&1 | ForEach-Object { $_.ToString() })
    $exitCode = $LASTEXITCODE
    Add-Content -LiteralPath $rawPath -Value ("--- repetition $rep exit=$exitCode ---")
    Add-Content -LiteralPath $rawPath -Value $output
    $output | Write-Output
    if ($exitCode -ne 0) { throw "B580 D3D12 shader benchmark failed in repetition $rep (exit $exitCode). See $rawPath." }
    $waveLines = @($output | Where-Object { $_ -match '^wave(16|32) firstPsoCpuMs=' })
    if ($waveLines.Count -ne 2 -or @($output | Where-Object { $_ -match '^wave(16|32)Correctness=PASS' }).Count -ne 2) { throw "Missing wave timing or correctness result in repetition $rep. See $rawPath." }
    $submitLine = $output | Where-Object { $_ -match '^emptySubmitCount=' } | Select-Object -First 1
    $descriptorLine = $output | Where-Object { $_ -match '^descriptorWrites=' } | Select-Object -First 1
    $barrierLine = $output | Where-Object { $_ -match '^barrierCount=' } | Select-Object -First 1
    $copyLine = $output | Where-Object { $_ -match '^copyBytesPerIteration=' } | Select-Object -First 1
    if (-not $submitLine -or -not $descriptorLine -or -not $barrierLine -or -not $copyLine) { throw "Missing base D3D12 measurements in repetition $rep. See $rawPath." }
    if ($submitLine -notmatch 'nsPerSubmit=([0-9.]+)' -or $descriptorLine -notmatch 'nsPerWrite=([0-9.]+)' -or
        $barrierLine -notmatch 'recordCpuMs=([0-9.]+) submitAndFenceMs=([0-9.]+)' -or
        $copyLine -notmatch 'endToEndMiBPerSecond=([0-9.]+)') { throw "Could not parse base D3D12 measurements in repetition $rep." }
    $baseMetrics = [pscustomobject]@{ EmptySubmissionNs = [double]($submitLine -replace '^.*nsPerSubmit=([0-9.]+).*$','$1'); DescriptorWriteNs = [double]($descriptorLine -replace '^.*nsPerWrite=([0-9.]+).*$','$1'); BarrierRecordingMs = [double]($barrierLine -replace '^.*recordCpuMs=([0-9.]+).*$','$1'); BarrierSubmitAndFenceMs = [double]($barrierLine -replace '^.*submitAndFenceMs=([0-9.]+).*$','$1'); CopyEndToEndMiBPerSecond = [double]($copyLine -replace '^.*endToEndMiBPerSecond=([0-9.]+).*$','$1') }
    $measurements = @{}
    foreach ($line in $waveLines) {
        if ($line -notmatch '^wave(16|32) firstPsoCpuMs=([0-9.]+) warmPsoCpuMsMedian=([0-9.]+) dispatchGpuMsMedian=([0-9.]+)') { throw "Unrecognized wave result: $line" }
        $measurements[$Matches[1]] = [pscustomobject]@{ FirstPsoCpuMs = [double]$Matches[2]; WarmPsoCpuMsMedian = [double]$Matches[3]; DispatchGpuMsMedian = [double]$Matches[4] }
    }
    $runs.Add([pscustomobject]@{ Repetition = $rep; BaseD3D12 = $baseMetrics; Wave16 = $measurements['16']; Wave32 = $measurements['32']; Correctness = 'PASS' })
}
$medians = foreach ($wave in @('16', '32')) {
    $values = @($runs | ForEach-Object { if ($wave -eq '16') { $_.Wave16.DispatchGpuMsMedian } else { $_.Wave32.DispatchGpuMsMedian } } | Sort-Object)
    [pscustomobject]@{ WaveSize = [int]$wave; Repetitions = $Repetitions; MedianDispatchGpuMs = $values[[int][math]::Floor($values.Count / 2)] }
}
$baseSummary = foreach ($property in @('EmptySubmissionNs', 'DescriptorWriteNs', 'BarrierRecordingMs', 'BarrierSubmitAndFenceMs', 'CopyEndToEndMiBPerSecond')) {
    $values = @($runs | ForEach-Object { $_.BaseD3D12.$property } | Sort-Object)
    [pscustomobject]@{ Metric = $property; Median = $values[[int][math]::Floor($values.Count / 2)] }
}
$report = [pscustomobject]@{ Adapter = 'Selected by PCI ID 8086:e20b'; ShaderModel = 'cs_6_6'; Workload = 'Synthetic 262144-element wave reduction, 12 math iterations, 10 dispatches per GPU timestamp sample'; Runs = $runs; Summary = [pscustomobject]@{ Waves = $medians; BaseD3D12 = $baseSummary }; RawLog = $rawPath }
$report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'results.json') -Encoding utf8
Write-Host "Wave benchmark report: $(Join-Path $OutputDirectory 'results.json')"
