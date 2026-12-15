$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'xess-exit-trace.ps1')
$src = 'CloseHandle(hRenderThread); return static_cast<char>(msg.wParam);'
$patched = Add-XessExitTrace $src
if ($patched.IndexOf('GetExitCodeThread') -lt 0 -or
    $patched.IndexOf('GetExitCodeThread') -gt $patched.IndexOf('CloseHandle') -or
    -not $patched.Contains($src)) { throw 'Incorrect exit trace placement' }
$ok = 'FG_EXIT message=18 quit=1 wparam=0 return=0 threadKnown=1 thread=0'
Assert-XessExit @($ok, 'PROCESS_EXIT=0')
foreach ($bad in @($ok.Replace('thread=0','thread=1'), $ok.Replace('return=0','return=1'), 'missing')) {
    try { Assert-XessExit @($bad, 'PROCESS_EXIT=0') } catch { continue }
    throw "Accepted $bad"
}
try { Assert-XessExit @($ok, 'PROCESS_EXIT=1') } catch { return }
throw 'Accepted failed process'
