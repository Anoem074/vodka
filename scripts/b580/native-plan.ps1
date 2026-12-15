# Data only. Never launch VODKA or modify the environment.
$ErrorActionPreference = 'Stop'
$config = Get-Content -Raw (Join-Path $PSScriptRoot 'native.json') | ConvertFrom-Json
if ($config.profile -ne 'series-x' -or ($config.output -join 'x') -ne '1920x1080' -or
    ($config.requiredInternal -join 'x') -ne '1920x1080' -or
    $config.settings.upscaler -ne 'xess' -or $config.settings.upscaler_mode -ne 'native' -or
    $config.settings.frame_generation -ne 'off' -or $config.environment.LARP_XESS_FG -ne '0') {
    throw 'Expected Series X XeSS native AA without FG'
}
foreach ($case in $config.cases.PSObject.Properties) {
    if ($case.Name -eq 'baseline') { continue }
    $delta = @($case.Value.PSObject.Properties | ForEach-Object { $_ })
    if ($delta.Count -ne 1 -or $delta[0].Name -notin @('LARP_SUBRENDER_WORKERS','LARP_IN_WORLD_PIPELINE_WORKERS','LARP_ASYNC_COMPUTE') -or
        $config.environment.($delta[0].Name) -eq $delta[0].Value) { throw "Invalid variant $($case.Name)" }
    foreach ($route in $config.routes) {
        foreach ($pair in 1..$config.pairs) {
            $order = @('baseline', $case.Name)
            if ($pair % 2 -eq 0) { [array]::Reverse($order) }
            foreach ($label in $order) {
                $values = [ordered]@{}
                foreach ($item in $config.environment.PSObject.Properties) { $values[$item.Name] = $item.Value }
                if ($label -ne 'baseline') { $values[$delta[0].Name] = $delta[0].Value }
                [pscustomobject]@{
                    Route = $route
                    Variant = $case.Name
                    Pair = $pair
                    Label = $label
                    Environment = $values
                    WarmupSeconds = $config.warmupSeconds
                    DurationSeconds = $config.durationSeconds
                }
            }
        }
    }
}
