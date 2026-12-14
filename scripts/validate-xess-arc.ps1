<#
.SYNOPSIS
Build and run Intel's official XeSS 3.0.2 D3D12 samples on a selected DXGI adapter.
.DESCRIPTION
Runs legally generated synthetic sample scenes. The SR sample is locally cloned for each
quality setting; Intel's SDK files are left untouched. XeSS-FG's -mfg_count is the number
of interpolated frames (1/2/3 means 2x/3x/4x total pictures).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string]$SdkRoot,
    [string]$RuntimeRoot = (Join-Path $PSScriptRoot '..\target\debug\xess'),
    [string]$BuildRoot = (Join-Path $PSScriptRoot '..\target\intel-arc-validation'),
    [int]$GpuId = 0,
    [int]$Frames = 240,
    [int]$SrSeconds = 8,
    [int[]]$InterpolatedFrames = @(1, 2, 3)
)

$ErrorActionPreference = 'Stop'
$SdkRoot = (Resolve-Path -LiteralPath $SdkRoot).Path
$RuntimeRoot = (Resolve-Path -LiteralPath $RuntimeRoot).Path
$BuildRoot = [IO.Path]::GetFullPath($BuildRoot)
$runBuildRoot = Join-Path $BuildRoot ("run-{0}" -f [guid]::NewGuid().ToString('N'))
$cmake = Get-Command cmake.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source
if (-not $cmake) {
    $cmake = Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages') -Filter cmake.exe -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Directory.Name -eq 'bin' } | Select-Object -First 1 -ExpandProperty FullName
}
if (-not $cmake) { throw 'CMake was not found. Install Kitware CMake from its official Windows package or add cmake.exe to PATH.' }
$cmakeArgs = @('-G', 'Visual Studio 17 2022', '-A', 'x64')
$logRoot = Join-Path $BuildRoot 'logs'
New-Item -ItemType Directory -Force -Path $BuildRoot, $logRoot | Out-Null

foreach ($dll in @('libxess.dll', 'libxess_fg.dll', 'libxell.dll')) {
    if (-not (Test-Path -LiteralPath (Join-Path $RuntimeRoot $dll) -PathType Leaf)) {
        throw "Verified XeSS runtime is missing $dll under '$RuntimeRoot'. Install it with scripts/get-runtimes.ps1 first."
    }
}
if (-not (Test-Path -LiteralPath (Join-Path $RuntimeRoot 'LICENSE.txt') -PathType Leaf)) {
    throw "Intel's XeSS license is missing from '$RuntimeRoot'."
}

$listenerSource = @'
using System;
using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Threading;
public sealed class ArcDebugOutputCapture : IDisposable {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern IntPtr CreateEvent(IntPtr sa, bool manual, bool initial, string name);
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern IntPtr CreateFileMapping(IntPtr file, IntPtr attrs, uint protect, uint high, uint low, string name);
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern IntPtr MapViewOfFile(IntPtr mapping, uint access, uint high, uint low, UIntPtr bytes);
  [DllImport("kernel32.dll")] static extern bool SetEvent(IntPtr ev);
  [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr ev, uint ms);
  [DllImport("kernel32.dll")] static extern bool UnmapViewOfFile(IntPtr p);
  [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
  readonly IntPtr ready, data, mapping, view; readonly Thread thread; volatile bool stop;
  public ConcurrentQueue<string> Lines {get;} = new ConcurrentQueue<string>();
  public ArcDebugOutputCapture() {
    ready=CreateEvent(IntPtr.Zero,false,false,"DBWIN_BUFFER_READY"); data=CreateEvent(IntPtr.Zero,false,false,"DBWIN_DATA_READY");
    mapping=CreateFileMapping(new IntPtr(-1),IntPtr.Zero,4,0,4096,"DBWIN_BUFFER"); view=MapViewOfFile(mapping,0xF001F,0,0,(UIntPtr)4096);
    if(ready==IntPtr.Zero||data==IntPtr.Zero||mapping==IntPtr.Zero||view==IntPtr.Zero) throw new InvalidOperationException("DBWIN init failed: "+Marshal.GetLastWin32Error());
    thread=new Thread(Run){IsBackground=true}; thread.Start();
  }
  void Run(){ while(!stop){ SetEvent(ready); if(WaitForSingleObject(data,1000)==0){int pid=Marshal.ReadInt32(view); string s=Marshal.PtrToStringAnsi(IntPtr.Add(view,4))??""; Lines.Enqueue(pid+": "+s.TrimEnd('\0','\r','\n')); } } }
  public void Dispose(){stop=true;SetEvent(ready);thread.Join(1500);UnmapViewOfFile(view);CloseHandle(mapping);CloseHandle(data);CloseHandle(ready);}
}
'@
if (-not ('ArcDebugOutputCapture' -as [type])) { Add-Type -TypeDefinition $listenerSource }

function Build-Sample {
    param([string]$Source, [string]$Build, [string]$Target)
    & $cmake -S $Source -B $Build @cmakeArgs
    if ($LASTEXITCODE -ne 0) { throw "CMake configure failed for $Target (exit $LASTEXITCODE)." }
    & $cmake --build $Build --config Release --target $Target
    if ($LASTEXITCODE -ne 0) { throw "CMake build failed for $Target (exit $LASTEXITCODE)." }
}

function Install-SampleRuntime {
    param([string]$Directory)
    New-Item -ItemType Directory -Force -Path $Directory | Out-Null
    foreach ($dll in @('libxess.dll', 'libxess_fg.dll', 'libxell.dll')) {
        Copy-Item -LiteralPath (Join-Path $RuntimeRoot $dll) -Destination (Join-Path $Directory $dll) -Force
    }
    Copy-Item -LiteralPath (Join-Path $RuntimeRoot 'LICENSE.txt') -Destination (Join-Path $Directory 'LICENSE-XeSS.txt') -Force
}

function Invoke-Sample {
    param(
        [string]$Name, [string]$Executable, [string]$WorkingDirectory,
        [string[]]$Arguments, [string]$LogPath, [int]$DurationSeconds = 0,
        [switch]$AllowNonZeroExit
    )
    $capture = [ArcDebugOutputCapture]::new()
    try {
        $process = Start-Process -FilePath $Executable -ArgumentList $Arguments -WorkingDirectory $WorkingDirectory -PassThru
        if ($DurationSeconds -gt 0) {
            Start-Sleep -Seconds $DurationSeconds
            $process.Refresh()
            if (-not $process.HasExited) { $null = $process.CloseMainWindow() }
            if (-not $process.WaitForExit(20000)) {
                Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                throw "$Name did not shut down after WM_CLOSE."
            }
        } elseif (-not $process.WaitForExit(90000)) {
            $null = $process.CloseMainWindow()
            if (-not $process.WaitForExit(20000)) {
                Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue
                throw "$Name did not finish its finite frame run."
            }
        }
        $process.Refresh()
        Start-Sleep -Milliseconds 250
        $lines = @($capture.Lines.ToArray() | Where-Object { $_ -like "$($process.Id):*" } | ForEach-Object { $_.Substring("$($process.Id): ".Length) })
        $lines += "PROCESS_EXIT=$($process.ExitCode)"
        [IO.File]::WriteAllLines($LogPath, $lines, [Text.UTF8Encoding]::new($false))
        $adapter = $lines | Where-Object { $_ -match 'Selected adapter:|Selected GPU:' } | Select-Object -First 1
        if ($adapter -notmatch 'Arc\(TM\) B580') { throw "$Name did not identify the Arc B580. See '$LogPath'. Adapter: $adapter" }
        if ($process.ExitCode -ne 0 -and -not $AllowNonZeroExit) { throw "$Name exited with $($process.ExitCode). See '$LogPath'." }
        $errors = @($lines | Where-Object { $_ -match 'failed with:|ERROR|Error:' })
        Write-Host ("Observed {0}: process exit {1}; {2}; log={3}" -f $Name, $process.ExitCode, $adapter, $LogPath)
        foreach ($line in $errors) { "  diagnostic: $line" }
        return $lines
    } finally { $capture.Dispose() }
}

$srModes = @(
    @{ Name = 'ultra-performance'; Enum = 'XESS_QUALITY_SETTING_ULTRA_PERFORMANCE' },
    @{ Name = 'performance'; Enum = 'XESS_QUALITY_SETTING_PERFORMANCE' },
    @{ Name = 'balanced'; Enum = 'XESS_QUALITY_SETTING_BALANCED' },
    @{ Name = 'quality'; Enum = 'XESS_QUALITY_SETTING_QUALITY' },
    @{ Name = 'ultra-quality'; Enum = 'XESS_QUALITY_SETTING_ULTRA_QUALITY' },
    @{ Name = 'ultra-quality-plus'; Enum = 'XESS_QUALITY_SETTING_ULTRA_QUALITY_PLUS' },
    @{ Name = 'aa'; Enum = 'XESS_QUALITY_SETTING_AA' }
)
foreach ($mode in $srModes) {
    $source = Join-Path (Join-Path $SdkRoot 'samples') ("vodka-validation-sr-{0}-{1}" -f $mode.Name, [guid]::NewGuid().ToString('N'))
    Copy-Item -LiteralPath (Join-Path $SdkRoot 'samples\basic_sample_super_resolution_dx12') -Destination $source -Recurse
    $header = Join-Path $source 'basic_sample_d3d12.h'
    $text = Get-Content -LiteralPath $header -Raw
    $pattern = 'const xess_quality_settings_t m_quality = [A-Z_]+;'
    if (-not [regex]::IsMatch($text, $pattern)) { throw "Could not find the XeSS quality setting in the local sample copy ($($mode.Name))." }
    $updated = [regex]::Replace($text, $pattern, "const xess_quality_settings_t m_quality = $($mode.Enum);", 1)
    Set-Content -LiteralPath $header -Value $updated -NoNewline
    $build = Join-Path $runBuildRoot ("sr-{0}" -f $mode.Name)
    Build-Sample -Source $source -Build $build -Target 'BasicSampleD3D12'
    $out = Join-Path $build 'bin\Release'
    Install-SampleRuntime -Directory $out
    $exe = Join-Path $out 'BasicSampleD3D12.exe'
    $log = Join-Path $logRoot ("sr-{0}.log" -f $mode.Name)
    Invoke-Sample -Name ("XeSS-SR {0}" -f $mode.Name) -Executable $exe -WorkingDirectory $out -Arguments @('-gpu_id', "$GpuId") -LogPath $log -DurationSeconds $SrSeconds | Out-Null
}

$fgSource = Join-Path $SdkRoot 'samples\basic_sample_frame_generation'
$fgValidationSource = Join-Path (Join-Path $SdkRoot 'samples') ("vodka-validation-fg-{0}" -f [guid]::NewGuid().ToString('N'))
Copy-Item -LiteralPath $fgSource -Destination $fgValidationSource -Recurse
. (Join-Path $PSScriptRoot 'xess-exit-trace.ps1')
$window = Join-Path $fgValidationSource 'Win32Application.cpp'
Set-Content -LiteralPath $window -Value (Add-XessExitTrace (Get-Content -LiteralPath $window -Raw)) -NoNewline
$fgCpp = Join-Path $fgValidationSource 'basic_sample.cpp'
$fgText = Get-Content -LiteralPath $fgCpp -Raw
$statusPattern = '(?s)ThrowIfFailed\(xefgSwapChainGetLastPresentStatus.*?\);'
$fgText = [regex]::Replace($fgText, $statusPattern, [System.Text.RegularExpressions.MatchEvaluator]{
    param($match)
    $match.Value + [Environment]::NewLine + '    DebugPrintf("FRAME_STATUS=%u,%d\n", m_frameCounter, (int)m_lastPresentStatus.frameGenResult);'
}, 1)
if ($fgText -notmatch 'FRAME_STATUS=') { throw 'Could not instrument XeSS-FG per-present status in the private SDK sample copy.' }
$fgText = [regex]::Replace($fgText, '(?s)ThrowIfFailed\(xefgSwapChainDestroy.*?\);', [System.Text.RegularExpressions.MatchEvaluator]{
    param($match)
    $match.Value + [Environment]::NewLine + '    DebugPrintf("VALIDATION_FG_CONTEXT_DESTROY_OK\n");'
}, 1)
$fgText = [regex]::Replace($fgText, '(?s)ThrowIfFailed\(xellDestroyContext.*?\);', [System.Text.RegularExpressions.MatchEvaluator]{
    param($match)
    $match.Value + [Environment]::NewLine + '    DebugPrintf("VALIDATION_XELL_CONTEXT_DESTROY_OK\n");'
}, 1)
Set-Content -LiteralPath $fgCpp -Value $fgText -NoNewline
$fgBuild = Join-Path $runBuildRoot 'fg'
Build-Sample -Source $fgValidationSource -Build $fgBuild -Target 'basic_xess_fg_sample'
$fgOut = Join-Path $fgBuild 'bin\Release'
Install-SampleRuntime -Directory $fgOut
foreach ($count in $InterpolatedFrames) {
    if ($count -lt 1 -or $count -gt 3) { throw 'XeSS 3.0.2 sample validation accepts 1–3 interpolated frames (2x–4x total).' }
    $multiplier = $count + 1
    $log = Join-Path $logRoot ("fg-{0}x.log" -f $multiplier)
    $lines = Invoke-Sample -Name ("XeSS-FG {0}x with XeLL" -f $multiplier) -Executable (Join-Path $fgOut 'basic_xess_fg_sample.exe') -WorkingDirectory $fgOut -Arguments @('-gpu_id', "$GpuId", '-max_frames', "$Frames", '-mfg_count', "$count", '-tag_interpolated_frames', '1') -LogPath $log -AllowNonZeroExit
    $successfulFrames = @($lines | Where-Object { $_ -match 'FRAME_STATUS=(\d+),0' -and [int]$Matches[1] -ge 8 })
    $lateErrors = @($lines | Where-Object { $_ -match 'FRAME_STATUS=(\d+),-' -and [int]$Matches[1] -ge 8 })
    if ($successfulFrames.Count -lt 8) { throw "XeSS-FG $($multiplier)x did not produce at least eight steady-state successful frame-generation statuses. See '$log'." }
    if ($lateErrors.Count) { throw "XeSS-FG $($multiplier)x had frame-generation errors after warm-up. See '$log'." }
    if ($lines -notcontains 'VALIDATION_FG_CONTEXT_DESTROY_OK' -or $lines -notcontains 'VALIDATION_XELL_CONTEXT_DESTROY_OK') {
        throw "XeSS-FG $($multiplier)x did not confirm both FG and XeLL context destruction. See '$log'."
    }
    Assert-XessExit $lines
    Write-Host ("PASS XeSS-FG {0}x: {1} steady-state successful presents; FG/XeLL contexts destroyed; process exit recorded in log." -f $multiplier, $successfulFrames.Count)
}

"All requested XeSS Arc sample runs completed. Logs: $logRoot"
