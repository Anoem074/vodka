# Compile and validate DXIL without loading D3D12 or creating a device.
[CmdletBinding()]
param([string]$Dxc = (Get-ChildItem "${env:ProgramFiles(x86)}/Windows Kits/10/bin/*/x64/dxc.exe" |
    Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName))
$ErrorActionPreference = 'Stop'
if (-not $Dxc) { throw 'Windows SDK DXC required' }
$dir = Join-Path ([IO.Path]::GetTempPath()) ("b580-" + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $dir
foreach ($entry in 'Typed','InlineRay','Mesh','Arguments','Reduce16','Reduce32') {
    $target = if ($entry -eq 'Mesh') { 'ms_6_6' } else { 'cs_6_6' }
    $name = $entry -replace '\d+$',''
    $defines = @()
    if ($entry -match 'Reduce(16|32)') { $defines = @('-D', "LANES=$($Matches[1])") }
    $out = Join-Path $dir "$entry.dxil"
    & $Dxc -WX -O3 -T $target -E $name @defines -Fo $out "$PSScriptRoot/probes.hlsl"
    if ($LASTEXITCODE -ne 0) { throw "Compile failed for $entry" }
    $dump = (& $Dxc -dumpbin $out) -join "`n"
    $op = switch ($name) {
        Typed { 'atomicBinOp' }
        InlineRay { 'rayQuery_TraceRayInline' }
        Mesh { 'setMeshOutputCounts' }
        Arguments { 'bufferStore|rawBufferStore' }
        Reduce { 'waveActiveOp' }
    }
    if ($LASTEXITCODE -ne 0 -or $dump -notmatch $op) { throw "Missing $op for $entry" }
    "Validated $entry ($target)"
    Remove-Item -LiteralPath $out
}
Remove-Item -LiteralPath $dir
