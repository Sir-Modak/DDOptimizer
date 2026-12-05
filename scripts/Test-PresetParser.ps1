[CmdletBinding()]
param([Parameter(Mandatory)][string]$InputFile,[Parameter(Mandatory)][string]$OutputFile,[Parameter(Mandatory)][string]$Core,[Parameter(Mandatory)][string]$Managed,[ValidateSet('User','Diagnostic')][string]$Mode='User')
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
. (Join-Path $PSScriptRoot 'UserPreset.ps1')
function Read-NativePreset([byte[]]$Bytes,[string]$Core,[string]$Managed,[bool]$Diagnostic) {
    $expected=@{'UnityEngine.CoreModule.dll'='A2FCD98B8E1C9BE221D2B2F3A7089119669D14BA00512A746B27E663EB735467';'UnityEngine.dll'='86B4035060A6B1A05036C94829E7F0F9F020F773A2EDAD514D91F37FB621D433'}
    foreach($name in @('UnityEngine.CoreModule.dll','UnityEngine.dll')) {
        $file=Join-Path $Managed $name
        if ((Get-DDHash $file) -cne $expected[$name]) { throw 'preset-native-unity-hash' }
        [void][Reflection.Assembly]::LoadFrom($file)
    }
    $file=Join-Path $Core 'BepInEx.dll'
    if ((Get-DDHash $file) -cne 'A64AC503266928D4A939821FBA912B0510BA4AF50A9649072F0C408146ABAD63') { throw 'preset-native-parser-hash' }
    $assembly=[Reflection.Assembly]::LoadFrom($file)
    $type=$assembly.GetType('BepInEx.Configuration.ConfigFile',$true)
    $metaType=$assembly.GetType('BepInEx.BepInPlugin',$true)
    $metadata=[Activator]::CreateInstance($metaType,[object[]]@('org.ddoptimizer.core','DD Optimizer','0.2.0'))
    $ctor=$type.GetConstructor([type[]]@([string],[bool],$metaType))
    $bind=@($type.GetMethods()|Where-Object {$_.Name -eq 'Bind' -and $_.IsGenericMethodDefinition -and $_.GetParameters().Length -eq 4 -and $_.GetParameters()[0].ParameterType -eq [string] -and $_.GetParameters()[3].ParameterType -eq [string]})
    if (-not $ctor -or $bind.Count -ne 1) { throw 'preset-native-parser-binding' }
    $work=New-DDWorkDirectory
    try {
        $path=Join-Path $work 'test.cfg'
        Write-DDPresetNew $path $Bytes
        $cfg=$ctor.Invoke([object[]]@($path,$false,$metadata))
        $values=Get-DDPresetValues $Diagnostic
        $spec=@(
            @('General','Enabled',$true,'Enable optimizations.')
            @('Thumbnails','ExperimentalReleaseCpuCopy',$false,'Experimental optimization for validated workloads.')
            @('Thumbnails','ExperimentalReleasePooledDecoder',$false,'Experimental optimization for validated workloads.')
            @('Thumbnails','ExperimentalDirectAllocation',$false,'Experimental optimization for validated workloads.')
            @('Catalog','ExperimentalDeferredLayout',$false,'Experimental optimization for validated workloads.')
            @('Catalog','ExperimentalLazyVideoThumbnails',$false,'Experimental optimization for validated workloads.')
            @('Thumbnails','MinimumEdgeToReleaseCpuCopy',512,'Minimum long edge of a video preview eligible for CPU-copy release.')
            @('Performance','MaxFPS',60,'FPS cap when VSync is off. Set 0 to disable.')
            @('Performance','OverrideVSync',$false,'Opt in to replacing VSync with the FPS cap.')
            @('Diagnostics','Enabled',$false,'Write structured local benchmark markers.')
        )
        foreach($row in $spec) {
            $method=$bind[0].MakeGenericMethod([type[]]@($row[2].GetType()))
            $entry=$method.Invoke($cfg,[object[]]$row)
            $actual=([string]$entry.Value).ToLowerInvariant()
            if ($actual -cne $values[$row[0]][$row[1]]) { throw 'preset-native-parser-value' }
        }
        $cfg.Save()
        return ,([IO.File]::ReadAllBytes($path))
    } finally { Remove-Item -LiteralPath $work -Recurse -Force }
}

try {
    $bytes=Read-NativePreset ([IO.File]::ReadAllBytes($InputFile)) $Core $Managed ($Mode -eq 'Diagnostic')
    Write-DDPresetNew $OutputFile $bytes
    exit 0
} catch {
    $msg=$_.Exception.Message
    if ($msg -cmatch '^preset-native-[a-zA-Z0-9-]+$') { Write-Output $msg }
    else { Write-Output ('preset-native-'+$_.Exception.GetType().Name) }
    exit 1
}
