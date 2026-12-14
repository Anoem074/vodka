# Transform only the validation copy. Preserve Intel's original exit expression.
function Add-XessExitTrace([string]$Source) {
    $anchor = 'CloseHandle(hRenderThread);'
    if ($Source.Split([string[]]@($anchor), [StringSplitOptions]::None).Count -ne 2 -or
        -not $Source.Contains('return static_cast<char>(msg.wParam);')) {
        throw 'Unexpected XeSS-FG sample exit path'
    }
    $trace = @'
    DWORD renderResult = STILL_ACTIVE;
    const BOOL gotResult = GetExitCodeThread(hRenderThread, &renderResult);
    char exitTrace[256] = {};
    sprintf_s(exitTrace, "FG_EXIT message=%u quit=%d wparam=%llu return=%d threadKnown=%d thread=%lu\n",
        msg.message, int(msg.message == WM_QUIT), static_cast<unsigned long long>(msg.wParam),
        int(static_cast<char>(msg.wParam)), int(gotResult), renderResult);
    OutputDebugStringA(exitTrace);
'@
    return "#include <stdio.h>" + [Environment]::NewLine + $Source.Replace($anchor, $trace + [Environment]::NewLine + $anchor)
}

function Assert-XessExit([string[]]$Lines) {
    $trace = @($Lines | Where-Object { $_ -match 'FG_EXIT message=' })
    if ($trace.Count -ne 1 -or $trace[0] -notmatch 'return=0 threadKnown=1 thread=0\s*$' -or
        $Lines -notcontains 'PROCESS_EXIT=0') {
        throw "Unverified XeSS-FG termination. Inspect FG_EXIT and PROCESS_EXIT in the sample log. $trace"
    }
}
