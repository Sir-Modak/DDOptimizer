[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$SetupExe,
    [Parameter(Mandatory=$true)][string]$BepInExZip,
    [Parameter(Mandatory=$true)][string]$ExpectedRuntimeHash,
    [Parameter(Mandatory=$true)][string]$AcceptedRuntime
)

$ErrorActionPreference='Stop'
$ExpectedRuntimeHash=$ExpectedRuntimeHash.ToUpperInvariant()
$acceptedHash='B042F4A721003E0B42521E1D93576FDAB85B02B1A195C99D2B03457F1ABC4289'
$bepHash='F881201B79DA03E513BF97CDF39607FFA7F9E0D31A519B1AEECA8EB60F8309E7'

if(-not(Test-Path -LiteralPath $SetupExe -PathType Leaf)){throw '025-local-setup-missing'}
if((Get-FileHash -LiteralPath $BepInExZip -Algorithm SHA256).Hash -cne $bepHash){throw '025-local-bep-hash'}
if((Get-FileHash -LiteralPath $AcceptedRuntime -Algorithm SHA256).Hash -cne $acceptedHash){throw '025-local-accepted-runtime-hash'}

. (Join-Path $PSScriptRoot '..\scripts\Deployment.ps1')
$source=Find-DDInstallation ''
$managedSource=Split-Path -Parent $source.Assembly
$roots=@()

function New-025Fixture([string]$Name){
    $base=Join-Path $env:SystemDrive ('DDO025E2E-'+[guid]::NewGuid().ToString('N').Substring(0,8))
    $root=Join-Path $base ($Name+'\Dynamic Dungeons Editor')
    $managed=Join-Path $root 'Dynamic Dungeons Editor_Data\Managed'
    [void][IO.Directory]::CreateDirectory($managed)
    Copy-Item -LiteralPath $source.Exe -Destination (Join-Path $root 'Dynamic Dungeons Editor.exe')
    foreach($n in @('Assembly-CSharp.dll','UnityEngine.dll','UnityEngine.CoreModule.dll','UnityEngine.VideoModule.dll','UnityEngine.UI.dll','UnityEngine.UIModule.dll')){
        $src=Join-Path $managedSource $n
        if(-not(Test-Path -LiteralPath $src -PathType Leaf)){throw ('025-local-fixture-missing-'+$n)}
        Copy-Item -LiteralPath $src -Destination (Join-Path $managed $n)
    }
    $cfg=Join-Path $root 'BepInEx\config\org.ddoptimizer.core.cfg'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $cfg))
    $nl=[Environment]::NewLine
    [IO.File]::WriteAllText($cfg,('# original'+$nl+'[Custom]'+$nl+'Marker = '+$Name+$nl),[Text.UTF8Encoding]::new($false))
    $script:roots += $base
    [pscustomobject]@{Root=$root;Managed=$managed;Config=$cfg}
}

function Invoke-025PresetApply($Fixture,[string]$Core){
    $saved=$env:DDOPTIMIZER_E2E_ROOT
    try{
        $env:DDOPTIMIZER_E2E_ROOT=$Fixture.Root
        [void](Invoke-DDPresetApply $Fixture.Root $Core $Fixture.Managed $false)
    }finally{
        if($null -eq $saved){Remove-Item Env:DDOPTIMIZER_E2E_ROOT -ErrorAction SilentlyContinue}
        else{$env:DDOPTIMIZER_E2E_ROOT=$saved}
    }
}

function Invoke-025Setup($Fixture,[string]$Mode,[int]$Expected,[string]$Label){
    $log=Join-Path $env:TEMP ('ddo025-'+[guid]::NewGuid().ToString('N')+'.txt')
    $saved=@{
        DDOPTIMIZER_E2E_ROOT=$env:DDOPTIMIZER_E2E_ROOT
        DDOPTIMIZER_E2E_LOG=$env:DDOPTIMIZER_E2E_LOG
        HTTP_PROXY=$env:HTTP_PROXY
        HTTPS_PROXY=$env:HTTPS_PROXY
        ALL_PROXY=$env:ALL_PROXY
        NO_PROXY=$env:NO_PROXY
    }
    try{
        $env:DDOPTIMIZER_E2E_ROOT=$Fixture.Root
        $env:DDOPTIMIZER_E2E_LOG=$log
        $env:HTTP_PROXY='http://127.0.0.1:9'
        $env:HTTPS_PROXY='http://127.0.0.1:9'
        $env:ALL_PROXY='http://127.0.0.1:9'
        $env:NO_PROXY=''
        $p=Start-Process -FilePath $SetupExe -ArgumentList $Mode -PassThru -Wait -WindowStyle Hidden
        try{$code=$p.ExitCode}finally{$p.Dispose()}
        if(Test-Path -LiteralPath $log){
            Get-Content -LiteralPath $log | ForEach-Object { Write-Host ($Label+'_RECEIPT='+$_) }
        }
        if($code -ne $Expected){throw ($Label+'-exit-'+$code+'-expected-'+$Expected)}
    }finally{
        foreach($key in $saved.Keys){
            if($null -eq $saved[$key]){Remove-Item -Path ('Env:'+$key) -ErrorAction SilentlyContinue}
            else{Set-Item -Path ('Env:'+$key) -Value $saved[$key]}
        }
        Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
    }
}

function Assert-025Clean($Fixture,[string]$OriginalConfigHash){
    if((Get-FileHash -LiteralPath $Fixture.Config -Algorithm SHA256).Hash -cne $OriginalConfigHash){throw '025-local-config-not-restored'}
    foreach($rel in @('DDOptimizer-0.2-install.json','BepInEx\plugins\DDOptimizer.dll','winhttp.dll','BepInEx\core\BepInEx.dll')){
        if(Test-Path -LiteralPath (Join-Path $Fixture.Root $rel)){throw ('025-local-residual-'+$rel)}
    }
}

try{
    $clean=New-025Fixture 'clean'
    $cleanOriginal=(Get-FileHash -LiteralPath $clean.Config -Algorithm SHA256).Hash
    Invoke-025Setup $clean '/install-only-e2e' 0 'CLEAN_INSTALL'
    $cleanPlugin=Join-Path $clean.Root 'BepInEx\plugins\DDOptimizer.dll'
    if((Get-FileHash -LiteralPath $cleanPlugin -Algorithm SHA256).Hash -cne $ExpectedRuntimeHash){throw '025-local-clean-runtime'}
    Invoke-025Setup $clean '/uninstall-only-e2e' 0 'CLEAN_REMOVE'
    Assert-025Clean $clean $cleanOriginal
    Write-Host 'DDO025_CLEAN_INSTALL_UNINSTALL=PASS'

    $upgrade=New-025Fixture 'upgrade-public-predecessor'
    $upgradeOriginal=(Get-FileHash -LiteralPath $upgrade.Config -Algorithm SHA256).Hash

    . (Join-Path $PSScriptRoot '..\installer\payload\UserPreset.ps1')
    $script:DDPresetPlugin=$acceptedHash
    $work=New-DDWorkDirectory
    try{
        $loader=Expand-DDLoader $work $BepInExZip
        Invoke-DDInstall $upgrade.Root $AcceptedRuntime $loader $acceptedHash
        Invoke-025PresetApply $upgrade (Join-Path $loader 'BepInEx\core')
    }finally{
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }

    $plugin=Join-Path $upgrade.Root 'BepInEx\plugins\DDOptimizer.dll'
    $txn=Join-Path $upgrade.Root 'DDOptimizer-0.2-gui-preset\transaction.json'
    if((Get-FileHash -LiteralPath $plugin -Algorithm SHA256).Hash -cne $acceptedHash){throw '025-local-predecessor-install'}
    $configured=(Get-FileHash -LiteralPath $upgrade.Config -Algorithm SHA256).Hash
    $txnBefore=(Get-FileHash -LiteralPath $txn -Algorithm SHA256).Hash

    Invoke-025Setup $upgrade '/install-only-e2e' 0 'UPGRADE_024_TO_025'
    if((Get-FileHash -LiteralPath $plugin -Algorithm SHA256).Hash -cne $ExpectedRuntimeHash){throw '025-local-upgrade-runtime'}
    if((Get-FileHash -LiteralPath $upgrade.Config -Algorithm SHA256).Hash -cne $configured){throw '025-local-upgrade-config-changed'}
    if((Get-FileHash -LiteralPath $txn -Algorithm SHA256).Hash -cne $txnBefore){throw '025-local-upgrade-transaction-changed'}
    $journal=Get-Content -LiteralPath (Join-Path $upgrade.Root 'DDOptimizer-0.2-install.json') -Raw | ConvertFrom-Json
    if([string]$journal.PluginSHA256 -cne $ExpectedRuntimeHash){throw '025-local-upgrade-journal'}

    Invoke-025Setup $upgrade '/uninstall-only-e2e' 0 'UPGRADE_REMOVE'
    Assert-025Clean $upgrade $upgradeOriginal
    Write-Host 'DDO025_PUBLIC_PREDECESSOR_UPGRADE=PASS'
}finally{
    foreach($root in $roots){
        if(Test-Path -LiteralPath $root){
            try{Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction Stop}catch{}
        }
    }
}
