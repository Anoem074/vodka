[CmdletBinding()]
param(
    [string]$Launcher = (Join-Path $PSScriptRoot '..\..\dist\vodka-win64\vodka-launcher.exe'),
    [ValidateSet('Trace', 'ExtraOrdering', 'UnmergedBarriers', 'ReducedDepth', 'SingleQueue')]
    [string]$Mode = 'Trace',
    [switch]$FrameGenerationOff
)

$ErrorActionPreference = 'Stop'
$file = Get-Item -LiteralPath $Launcher
if ($file.PSIsContainer -or $file.Name -ne 'vodka-launcher.exe') {
    throw 'Select the portable VODKA launcher executable.'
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
foreach ($key in 'LARP_ARC_DIAG_COMPUTE_BARRIER', 'LARP_ARC_DIAG_LIST_LIMIT',
                 'LARP_BARRIER_MERGE', 'LARP_COALESCE_LIST_BARRIERS', 'LARP_ASYNC_COMPUTE') {
    $variables.Remove($key)
}
switch ($Mode) {
    'ExtraOrdering' { $variables['LARP_ARC_DIAG_COMPUTE_BARRIER'] = '1' }
    'UnmergedBarriers' {
        $variables['LARP_BARRIER_MERGE'] = '0'
        $variables['LARP_COALESCE_LIST_BARRIERS'] = '0'
    }
    'ReducedDepth' { $variables['LARP_ARC_DIAG_LIST_LIMIT'] = '16' }
    'SingleQueue' { $variables['LARP_ASYNC_COMPUTE'] = '0' }
}
if ($FrameGenerationOff) {
    $variables['LARP_FRAME_GENERATION'] = 'off'
}
[void][Diagnostics.Process]::Start($process)
