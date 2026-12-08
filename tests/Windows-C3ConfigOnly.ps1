[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$env:DD_P5_TOKEN=$null
[void][IO.Directory]::CreateDirectory($PackageDirectory)
[void][IO.Directory]::CreateDirectory($RunDirectory)
$r=[ordered]@{Schema=1;Status='failed';Revision=$env:GITHUB_SHA;EditorLaunched=$false;InstallationModified=$false;RuntimeRebuilt=$false}
try{
    $i=Find-DDInstallation
    $installed=Get-DDSafePath $i.Root $script:DDPlugin
    $journal=Get-DDSafePath $i.Root $script:DDJournal
    $cfg=Get-DDSafePath $i.Root 'BepInEx/config/org.ddoptimizer.core.cfg'
    if((Get-DDHash $installed) -cne '00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36' -or
       (Get-DDLoaderState $i.Root) -ne 'Pinned' -or (Read-DDJournal $i.Root).PluginSHA256 -cne (Get-DDHash $installed)){throw 'c3-baseline-identity'}
    $r.Before=@{Runtime=Get-DDHash $installed;Config=Get-DDHash $cfg;Journal=Get-DDHash $journal;Game=Get-DDHash $i.Assembly}
    $managed=Split-Path -Parent $i.Assembly
    $core=Get-DDSafePath $i.Root 'BepInEx/core'
    & (Join-Path $PSScriptRoot 'Test-C3Config.ps1') -Core $core -Managed $managed -Scratch (Join-Path $RunDirectory 'config-fixture')
    $r.ConfigFixture='passed-default-off-explicit-on-off'
    $r.After=@{Runtime=Get-DDHash $installed;Config=Get-DDHash $cfg;Journal=Get-DDHash $journal;Game=Get-DDHash $i.Assembly}
    if(@($r.Before.Keys|Where-Object {$r.Before[$_] -cne $r.After[$_]}).Count){throw 'c3-baseline-changed'}
    $r.Status='config-verified'
}catch{
    $r.Reason=$_.Exception.GetType().Name
    throw 'c3-config-incomplete'
}finally{
    $r|ConvertTo-Json -Depth 6|Set-Content -LiteralPath (Join-Path $PackageDirectory 'C3-config-receipt.json') -Encoding UTF8
}
