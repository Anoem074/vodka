$ErrorActionPreference = 'Stop'
$rows = @(& (Join-Path $PSScriptRoot 'native-plan.ps1'))
if ($rows.Count -ne 180) { throw 'Expected 6 comparisons x 3 routes x 5 pairs x 2 runs' }
for ($i = 0; $i -lt $rows.Count; $i += 2) {
    $a, $b = $rows[$i], $rows[$i+1]
    if ($a.Pair % 2 -eq 0) { $a, $b = $b, $a }
    if ($a.Label -ne 'baseline' -or $b.Label -ne $a.Variant -or $a.Route -ne $b.Route -or
        $a.Environment.LARP_XESS_FG -ne '0' -or $b.Environment.LARP_XESS_FG -ne '0') { throw "Pair at $i" }
    $changed = @($a.Environment.Keys | Where-Object { $a.Environment[$_] -ne $b.Environment[$_] })
    if ($changed.Count -ne 1) { throw "Expected one changed variable at $i" }
}
'Validated 90 native AA pairs. No game launched.'
