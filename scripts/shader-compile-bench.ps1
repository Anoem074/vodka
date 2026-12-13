<#
.SYNOPSIS
Measures DXC compilation throughput for deterministic synthetic compute shaders.
.DESCRIPTION
This is a compiler workload, not a game benchmark or a substitute for VODKA's
translated shader corpus. It uses no title assets. Each source exercises loops,
divergent control flow, vector math, UAV access and wave reductions. SM 6.6
WaveSize(16) and WaveSize(32) variants are compiled and DXC's normal DXIL
validation remains enabled. Repeat runs are separate compiler invocations;
the warm run benefits only from the OS file cache, not a DXC shader cache.
#>
[CmdletBinding()]
param(
    [string]$Dxc = $env:DXC,
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\target\intel-arc-validation\shader-compile-bench'),
    [int]$ShaderCount = 48,
    [int]$Repetitions = 2,
    [int[]]$WorkerCounts = @(4, 6, 8, 10, 12, 16)
)
$ErrorActionPreference = 'Stop'
if (-not $Dxc) {
    $Dxc = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'x64\dxc.exe' } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}
if (-not $Dxc -or -not (Test-Path -LiteralPath $Dxc -PathType Leaf)) { throw 'DXC not found. Set -Dxc or the DXC environment variable.' }
if ($ShaderCount -lt 2 -or $Repetitions -lt 1 -or $WorkerCounts.Where({ $_ -lt 1 }).Count) { throw 'ShaderCount must be >= 2, repetitions >= 1, and worker counts positive.' }
$Dxc = (Resolve-Path -LiteralPath $Dxc).Path
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
$sourceDirectory = Join-Path $OutputDirectory 'sources'
New-Item -ItemType Directory -Force -Path $sourceDirectory | Out-Null
$hlsl = @'
RWStructuredBuffer<float4> Output : register(u0);
cbuffer Parameters : register(b0) { uint Count; uint Seed; float Scale; float Bias; }
#ifndef WAVE_SIZE
#define WAVE_SIZE 32
#endif
[WaveSize(WAVE_SIZE)]
[numthreads(128, 1, 1)]
void main(uint3 dispatchId : SV_DispatchThreadID) {
    uint i = dispatchId.x;
    uint lane = WaveGetLaneIndex();
    if (i >= Count) return;
    float4 v = float4(i * 0.00013 + Seed, lane * 0.0031, (i ^ Seed) * 0.00071, 1.0);
    [unroll] for (uint k = 0; k < 12; ++k) {
        v = mad(v.yzwx, float4(0.91, 1.03, 0.97, 1.01), v * 0.37 + Bias);
        if (((i + k + Seed) & 7) < 3) v.xy = v.yx + v.xy * 0.13;
    }
    float sum = WaveActiveSum(v.x + v.y + v.z);
    Output[i] = v * Scale + sum * 0.00001;
}
'@
for ($i = 0; $i -lt $ShaderCount; $i++) {
    $path = Join-Path $sourceDirectory ('shader-{0:D4}.hlsl' -f $i)
    if (-not (Test-Path -LiteralPath $path) -or (Get-Content -LiteralPath $path -Raw) -cne $hlsl) {
        Set-Content -LiteralPath $path -Value $hlsl -Encoding utf8NoBOM
    }
}
$cases = @()
foreach ($wave in @(16, 32)) {
    foreach ($i in 0..($ShaderCount - 1)) {
        $cases += [pscustomobject]@{ Wave = $wave; Index = $i; Source = (Join-Path $sourceDirectory ('shader-{0:D4}.hlsl' -f $i)) }
    }
}
$runResults = [Collections.Generic.List[object]]::new()
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$ramGiB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 2)
Write-Host "DXC: $Dxc"
Write-Host "CPU: $($cpu.Name); logical processors: $($cpu.NumberOfLogicalProcessors); RAM: $ramGiB GiB"
Write-Host "Workload: $($cases.Count) shaders per repetition ($ShaderCount each wave width), cs_6_6, -O3; synthetic only."
$dxcVersionInfo = (Get-Item -LiteralPath $Dxc).VersionInfo
$dxcVersion = "file=$($dxcVersionInfo.FileVersion); product=$($dxcVersionInfo.ProductVersion)"
Write-Host "DXC version: $dxcVersion"

foreach ($workers in $WorkerCounts) {
    for ($rep = 1; $rep -le $Repetitions; $rep++) {
        $runDir = Join-Path $OutputDirectory ('jobs-{0:D2}-rep-{1:D2}' -f $workers, $rep)
        New-Item -ItemType Directory -Force -Path $runDir | Out-Null
        $stopWatchPath = Join-Path $runDir 'memory-watch.stop'
        Remove-Item -LiteralPath $stopWatchPath -Force -ErrorAction SilentlyContinue
        $memoryWatcher = Start-ThreadJob -ThrottleLimit 1 -ArgumentList $stopWatchPath -ScriptBlock {
            param($stopPath)
            [long]$peakWorkingSet = 0
            [long]$peakPrivate = 0
            $maxActive = 0
            while (-not (Test-Path -LiteralPath $stopPath)) {
                $processes = @(Get-Process -Name dxc -ErrorAction SilentlyContinue)
                $workingSet = [long](($processes | Measure-Object -Property WorkingSet64 -Sum).Sum)
                $private = [long](($processes | Measure-Object -Property PrivateMemorySize64 -Sum).Sum)
                if ($workingSet -gt $peakWorkingSet) { $peakWorkingSet = $workingSet }
                if ($private -gt $peakPrivate) { $peakPrivate = $private }
                if ($processes.Count -gt $maxActive) { $maxActive = $processes.Count }
                Start-Sleep -Milliseconds 40
            }
            [pscustomobject]@{ PeakWorkingSetMiB = [math]::Round($peakWorkingSet / 1MB, 2); PeakPrivateMiB = [math]::Round($peakPrivate / 1MB, 2); MaxActiveProcesses = $maxActive }
        }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        try {
            $results = @($cases | ForEach-Object -ThrottleLimit $workers -Parallel {
                $case = $_
                $outFile = Join-Path $using:runDir ('wave{0}-shader{1:D4}.dxil' -f $case.Wave, $case.Index)
                $arguments = @('-nologo', '-T', 'cs_6_6', '-E', 'main', '-HV', '2021', '-O3', '-D', "WAVE_SIZE=$($case.Wave)", $case.Source, '-Fo', $outFile)
                $proc = [Diagnostics.Process]::new()
                $proc.StartInfo = [Diagnostics.ProcessStartInfo]::new($using:Dxc)
                $proc.StartInfo.UseShellExecute = $false
                $proc.StartInfo.CreateNoWindow = $true
                $proc.StartInfo.RedirectStandardError = $true
                foreach ($argument in $arguments) { $proc.StartInfo.ArgumentList.Add($argument) }
                $timer = [Diagnostics.Stopwatch]::StartNew()
                try {
                    if (-not $proc.Start()) { throw 'Process.Start returned false' }
                    $stderr = $proc.StandardError.ReadToEnd()
                    $proc.WaitForExit()
                    $timer.Stop()
                    if ($proc.ExitCode -ne 0) { throw "wave$($case.Wave) shader$($case.Index): $stderr" }
                    [pscustomobject]@{ Wave = $case.Wave; Index = $case.Index; Milliseconds = $timer.Elapsed.TotalMilliseconds; Bytes = (Get-Item -LiteralPath $outFile).Length }
                } finally { $proc.Dispose() }
            })
        } finally {
            Set-Content -LiteralPath $stopWatchPath -Value 'stop'
            Wait-Job -Job $memoryWatcher -Timeout 5 | Out-Null
            $memory = Receive-Job -Job $memoryWatcher -ErrorAction SilentlyContinue | Select-Object -Last 1
            Remove-Job -Job $memoryWatcher -Force -ErrorAction SilentlyContinue
        }
        $sw.Stop()
        if ($errors.Count -or $results.Count -ne $cases.Count) { throw "DXC failed with $($errors.Count) errors; compiled $($results.Count)/$($cases.Count): $(@($errors) -join "`n")" }
        $perWave = foreach ($wave in @(16, 32)) {
            $waveRows = @($results | Where-Object Wave -eq $wave)
            [pscustomobject]@{ WaveSize = $wave; ShaderCount = $waveRows.Count; MeanCompileMs = [math]::Round(($waveRows | Measure-Object Milliseconds -Average).Average, 3); OutputMiB = [math]::Round((($waveRows | Measure-Object Bytes -Sum).Sum / 1MB), 3) }
        }
        $row = [pscustomobject]@{ Workers = $workers; Repetition = $rep; CacheLabel = $(if ($rep -eq 1) { 'cold-process' } else { 'warm-os-file-cache' }); ShaderCount = $cases.Count; WallMs = [math]::Round($sw.Elapsed.TotalMilliseconds, 2); ShadersPerSecond = [math]::Round($cases.Count / $sw.Elapsed.TotalSeconds, 2); PeakDxcWorkingSetMiB = $memory.PeakWorkingSetMiB; PeakDxcPrivateMiB = $memory.PeakPrivateMiB; MaxActiveDxcProcesses = $memory.MaxActiveProcesses; Wave16MeanCompileMs = $perWave[0].MeanCompileMs; Wave32MeanCompileMs = $perWave[1].MeanCompileMs }
        $runResults.Add($row)
        Write-Host ('workers={0,2} rep={1} cache={2,-18} wall_ms={3,9} shaders_per_s={4,8}' -f $workers, $rep, $row.CacheLabel, $row.WallMs, $row.ShadersPerSecond)
    }
}
$csv = Join-Path $OutputDirectory 'results.csv'
$json = Join-Path $OutputDirectory 'results.json'
$runResults | Export-Csv -NoTypeInformation -Encoding utf8 -LiteralPath $csv
[pscustomobject]@{ Dxc = $Dxc; DxcVersion = $dxcVersion; Cpu = $cpu.Name; LogicalProcessors = $cpu.NumberOfLogicalProcessors; RamGiB = $ramGiB; ShaderCountPerWave = $ShaderCount; WaveSizes = @(16, 32); Profile = 'cs_6_6'; Optimization = '-O3'; MemorySampling = 'Peak aggregate DXC working set and private bytes sampled every 40 ms; short process peaks may be missed.'; SyntheticOnly = $true; Note = 'Separate DXC process per shader. Repetition 2+ is warm OS file cache, not persistent DXIL cache. No GPU dispatch or game performance is measured.'; Runs = $runResults } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $json -Encoding utf8
Write-Host "Raw results: $csv"
Write-Host "Run metadata: $json"
