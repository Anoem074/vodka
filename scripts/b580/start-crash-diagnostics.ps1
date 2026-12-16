[CmdletBinding()]
param(
    [string]$Launcher = (Join-Path $PSScriptRoot '..\..\dist\vodka-win64\vodka-launcher.exe'),
    [ValidateSet('Trace', 'ExtraOrdering', 'UnmergedBarriers', 'ReducedDepth', 'SingleQueue', 'IndirectReadback', 'IndirectCheckpoint')]
    [string]$Mode = 'Trace',
    [switch]$FrameGenerationOff
)

$ErrorActionPreference = 'Stop'
$file = Get-Item -LiteralPath $Launcher
if ($file.PSIsContainer -or $file.Name -ne 'vodka-launcher.exe') {
    throw 'Select the portable VODKA launcher executable.'
}
if ($Mode -in 'SingleQueue', 'IndirectReadback', 'IndirectCheckpoint') {
    # The Windows launcher clears inherited LARP_ASYNC_COMPUTE and uses
    # its own Async Compute Queue setting. Verify the effective source.
    $config = Join-Path $file.DirectoryName 'launcher-config.json'
    if (!(Test-Path -LiteralPath $config -PathType Leaf) -and
        !(Test-Path -LiteralPath (Join-Path $file.DirectoryName 'vodka-portable.txt') -PathType Leaf)) {
        $legacy = 'F:/UserData/larp-launcher/launcher-config.json'
        $config = if (Test-Path -LiteralPath $legacy -PathType Leaf) {
            $legacy
        } else {
            Join-Path $env:APPDATA 'app.skuza.vodka/launcher-config.json'
        }
    }
    $saved = if (Test-Path -LiteralPath $config -PathType Leaf) {
        Get-Content -LiteralPath $config -Raw | ConvertFrom-Json
    }
    if ($saved.launch.asyncCompute -isnot [bool] -or $saved.launch.asyncCompute) {
        throw "$Mode requires Async Compute Queue Off in the launcher. Save it, close VODKA, and rerun."
    }
}
if (Get-Process vodka-launcher,larp-launcher,vodka -ErrorAction SilentlyContinue) {
    throw 'Close VODKA before starting an isolated diagnostic session.'
}

$process = [Diagnostics.ProcessStartInfo]::new($file.FullName)
$process.WorkingDirectory = $file.DirectoryName
$process.UseShellExecute = $false
$variables = $process.EnvironmentVariables
$variables['LARP_D3D12_DRED'] = '1'
$variables['LARP_ARC_CRASH_TRACE'] = '1'
$variables['LARP_ARC_PREP_TRACE_MS'] = '30'
foreach ($key in 'LARP_ARC_DIAG_COMPUTE_BARRIER', 'LARP_ARC_DIAG_LIST_LIMIT', 'LARP_ARC_DIAG_INDIRECT_READBACK', 'LARP_ARC_DIAG_INDIRECT_CHECKPOINT',
                 'LARP_BARRIER_MERGE', 'LARP_COALESCE_LIST_BARRIERS', 'LARP_ASYNC_COMPUTE') {
    $variables.Remove($key)
}
switch ($Mode) {
    'IndirectReadback' { $variables['LARP_ARC_DIAG_INDIRECT_READBACK'] = '1' }
    'IndirectCheckpoint' {
        $variables['LARP_ARC_DIAG_INDIRECT_READBACK'] = '1'
        $variables['LARP_ARC_DIAG_INDIRECT_CHECKPOINT'] = '1'
    }
    'ExtraOrdering' { $variables['LARP_ARC_DIAG_COMPUTE_BARRIER'] = '1' }
    'UnmergedBarriers' {
        $variables['LARP_BARRIER_MERGE'] = '0'
        $variables['LARP_COALESCE_LIST_BARRIERS'] = '0'
    }
    'ReducedDepth' { $variables['LARP_ARC_DIAG_LIST_LIMIT'] = '16' }
}
if ($FrameGenerationOff) {
    $variables['LARP_FRAME_GENERATION'] = 'off'
}
[void][Diagnostics.Process]::Start($process)
