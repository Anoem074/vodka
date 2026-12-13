<# Compile the repository's replacement shaders with the same profiles and DXC flags as apps/larp/build.rs. #>
[CmdletBinding()]
param(
    [string]$Dxc = $env:DXC,
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '..\target\intel-arc-validation\replacement-compile-bench'),
    [int]$Repetitions = 2,
    [int[]]$WorkerCounts = @(4, 6, 8, 10, 12, 16)
)
$ErrorActionPreference = 'Stop'
if (-not $Dxc) {
    $Dxc = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'x64\dxc.exe' } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}
if (-not $Dxc -or -not (Test-Path -LiteralPath $Dxc -PathType Leaf)) { throw 'DXC not found; set -Dxc or DXC.' }
if ($Repetitions -lt 1 -or $WorkerCounts.Where({ $_ -lt 1 }).Count) { throw 'Repetitions and worker counts must be positive.' }
$Dxc = (Resolve-Path -LiteralPath $Dxc).Path
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
$sourceDirectory = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\shaders\replace'))
if (-not (Test-Path -LiteralPath $sourceDirectory -PathType Container)) { throw "Replacement shader sources not found: $sourceDirectory" }
$profileByStage = @{ compute = 'cs_6_6'; pixel = 'ps_6_6'; vertex = 'vs_6_6'; mesh = 'ms_6_6' }
$cases = [Collections.Generic.List[object]]::new()
foreach ($source in Get-ChildItem -LiteralPath $sourceDirectory -Filter '*.hlsl' -File | Sort-Object Name) {
    $parts = $source.BaseName.Split('.')
    if ($parts.Count -ne 2 -or -not $profileByStage.ContainsKey($parts[1])) { throw "Unexpected replacement shader name: $($source.Name)" }
    $cases.Add([pscustomobject]@{ Source = $source.FullName; Name = $source.BaseName; Profile = $profileByStage[$parts[1]]; Optimization = '-O3'; Variant = '-O3' })
    if ($source.BaseName -eq '191ecaed66eea3b1.compute') {
        $cases.Add([pscustomobject]@{ Source = $source.FullName; Name = "$($source.BaseName).nvidia-od"; Profile = $profileByStage[$parts[1]]; Optimization = '-Od'; Variant = '-Od' })
    }
}
$dxcInfo = (Get-Item -LiteralPath $Dxc).VersionInfo
$version = "file=$($dxcInfo.FileVersion); product=$($dxcInfo.ProductVersion)"
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$ramGiB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 2)
Write-Host "DXC $version; $($cpu.Name); $($cpu.NumberOfLogicalProcessors) logical processors; $ramGiB GiB RAM"
Write-Host "Compiling $($cases.Count) repository replacement variants; exact app build profiles/flags, synthetic/game shaders not included."
$rows = [Collections.Generic.List[object]]::new()
foreach ($workers in $WorkerCounts) {
    for ($rep = 1; $rep -le $Repetitions; $rep++) {
        $runDir = Join-Path $OutputDirectory ('jobs-{0:D2}-rep-{1:D2}' -f $workers, $rep)
        New-Item -ItemType Directory -Force -Path $runDir | Out-Null
        $stopPath = Join-Path $runDir 'memory-watch.stop'
        Remove-Item -LiteralPath $stopPath -Force -ErrorAction SilentlyContinue
        $watcher = Start-ThreadJob -ThrottleLimit 1 -ArgumentList $stopPath -ScriptBlock {
            param($stop)
            [long]$peakWs = 0; [long]$peakPrivate = 0; $maxActive = 0
            while (-not (Test-Path -LiteralPath $stop)) {
                $procs = @(Get-Process -Name dxc -ErrorAction SilentlyContinue)
                $ws = [long](($procs | Measure-Object WorkingSet64 -Sum).Sum)
                $private = [long](($procs | Measure-Object PrivateMemorySize64 -Sum).Sum)
                if ($ws -gt $peakWs) { $peakWs = $ws }; if ($private -gt $peakPrivate) { $peakPrivate = $private }
                if ($procs.Count -gt $maxActive) { $maxActive = $procs.Count }
                Start-Sleep -Milliseconds 40
            }
            [pscustomobject]@{ PeakWorkingSetMiB = [math]::Round($peakWs / 1MB, 2); PeakPrivateMiB = [math]::Round($peakPrivate / 1MB, 2); MaxActive = $maxActive }
        }
        $timer = [Diagnostics.Stopwatch]::StartNew()
        try {
            $compiled = @($cases | ForEach-Object -ThrottleLimit $workers -Parallel {
                $case = $_
                $output = Join-Path $using:runDir ($case.Name + '.dxil')
                $args = @('-nologo', '-T', $case.Profile, '-E', 'main', '-HV', '2021', $case.Optimization, '-Qstrip_reflect', $case.Source, '-Fo', $output)
                $proc = [Diagnostics.Process]::new()
                $proc.StartInfo = [Diagnostics.ProcessStartInfo]::new($using:Dxc)
                $proc.StartInfo.UseShellExecute = $false; $proc.StartInfo.CreateNoWindow = $true; $proc.StartInfo.RedirectStandardError = $true
                foreach ($arg in $args) { $proc.StartInfo.ArgumentList.Add($arg) }
                $one = [Diagnostics.Stopwatch]::StartNew()
                try {
                    if (-not $proc.Start()) { throw "DXC did not start: $($case.Name)" }
                    $stderr = $proc.StandardError.ReadToEnd(); $proc.WaitForExit(); $one.Stop()
                    if ($proc.ExitCode -ne 0) { throw "$($case.Name) $($case.Profile) $($case.Optimization): $stderr" }
                    [pscustomobject]@{ Name = $case.Name; Variant = $case.Variant; Milliseconds = $one.Elapsed.TotalMilliseconds; Bytes = (Get-Item -LiteralPath $output).Length }
                } finally { $proc.Dispose() }
            })
        } finally {
            Set-Content -LiteralPath $stopPath -Value stop
            Wait-Job -Job $watcher -Timeout 5 | Out-Null
            $memory = Receive-Job -Job $watcher -ErrorAction SilentlyContinue | Select-Object -Last 1
            Remove-Job -Job $watcher -Force -ErrorAction SilentlyContinue
        }
        $timer.Stop()
        if ($compiled.Count -ne $cases.Count) { throw "Only compiled $($compiled.Count)/$($cases.Count) replacement variants; inspect $runDir." }
        $row = [pscustomobject]@{ Workers = $workers; Repetition = $rep; CacheLabel = $(if ($rep -eq 1) { 'cold-process' } else { 'warm-os-file-cache' }); ShaderVariants = $compiled.Count; WallMs = [math]::Round($timer.Elapsed.TotalMilliseconds, 2); VariantsPerSecond = [math]::Round($compiled.Count / $timer.Elapsed.TotalSeconds, 2); PeakDxcWorkingSetMiB = $memory.PeakWorkingSetMiB; PeakDxcPrivateMiB = $memory.PeakPrivateMiB; MaxActiveDxcProcesses = $memory.MaxActive }
        $rows.Add($row)
        Write-Host ('workers={0,2} rep={1} cache={2,-18} wall_ms={3,9} variants_per_s={4,8} peak_dxc_ws_mib={5,7} peak_dxc_private_mib={6,7}' -f $workers, $rep, $row.CacheLabel, $row.WallMs, $row.VariantsPerSecond, $row.PeakDxcWorkingSetMiB, $row.PeakDxcPrivateMiB)
    }
}
$csv = Join-Path $OutputDirectory 'results.csv'; $json = Join-Path $OutputDirectory 'results.json'
$rows | Export-Csv -NoTypeInformation -Encoding utf8 -LiteralPath $csv
[pscustomobject]@{ Dxc = $Dxc; DxcVersion = $version; Cpu = $cpu.Name; LogicalProcessors = $cpu.NumberOfLogicalProcessors; RamGiB = $ramGiB; SourceSet = 'shaders/replace'; ShaderVariantsPerRun = $cases.Count; Profiles = @('cs_6_6','ps_6_6','vs_6_6','ms_6_6'); Flags = @('-E main','-HV 2021','-O3','-Qstrip_reflect','one special -Od Blackwell variant'); MemorySampling = 'Peak DXC working set/private bytes sampled every 40 ms; brief peaks may be missed.'; SyntheticOnly = $false; Note = 'Measures repository replacement compilation only, not title shader translation, PSO cache behavior or game startup. Later repetitions benefit from OS file cache, not persistent DXIL cache.'; Runs = $rows } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $json -Encoding utf8
Write-Host "Raw results: $csv"
Write-Host "Run metadata: $json"
