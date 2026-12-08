[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$SetupExe,
    [Parameter(Mandatory=$true)][string]$BepInExZip
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '..\scripts\Deployment.ps1')
$source=Find-DDInstallation ''
$managedSource=Split-Path -Parent $source.Assembly
$expectedGame='A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A'
$expectedBep='F881201B79DA03E513BF97CDF39607FFA7F9E0D31A519B1AEECA8EB60F8309E7'
if((Get-FileHash -LiteralPath $source.Assembly -Algorithm SHA256).Hash -cne $expectedGame){throw 'matrix-source-game-hash'}
if((Get-FileHash -LiteralPath $BepInExZip -Algorithm SHA256).Hash -cne $expectedBep){throw 'matrix-source-bepinex-hash'}

$script:results=@()
$script:roots=@()

function New-MatrixFixture(
    [string]$Name,
    [bool]$Steam=$false,
    [string]$Build='26266074',
    [string]$PortableSub='Portable DD\Dynamic Dungeons Editor',
    [bool]$WrongHash=$false,
    [bool]$MissingExe=$false,
    [bool]$MissingAssembly=$false
) {
    $id=[guid]::NewGuid().ToString('N').Substring(0,8)
    $base=Join-Path $env:SystemDrive ('DDO-E2E-'+$id)
    $root=if($Steam){Join-Path $base 'steamapps\common\Dynamic Dungeons Editor'}else{Join-Path $base $PortableSub}
    [void][IO.Directory]::CreateDirectory((Join-Path $root 'Dynamic Dungeons Editor_Data\Managed'))
    Copy-Item -LiteralPath $source.Exe -Destination (Join-Path $root 'Dynamic Dungeons Editor.exe')
    foreach($n in @('Assembly-CSharp.dll','UnityEngine.CoreModule.dll','UnityEngine.dll')){
        $src=Join-Path $managedSource $n
        if(-not(Test-Path -LiteralPath $src -PathType Leaf)){throw ('matrix-source-missing-'+$n)}
        Copy-Item -LiteralPath $src -Destination (Join-Path $root ('Dynamic Dungeons Editor_Data\Managed\'+$n))
    }
    $cfg=Join-Path $root 'BepInEx\config\org.ddoptimizer.core.cfg'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $cfg))
    $nl=[Environment]::NewLine
    [IO.File]::WriteAllText($cfg,('# matrix original'+$nl+'[General]'+$nl+'Enabled = true'+$nl+'[Custom]'+$nl+'Marker = '+$Name+$nl),[Text.UTF8Encoding]::new($false))
    if($Steam){
        $steamapps=Join-Path $base 'steamapps'
        @(
            '"AppState"',
            '{',
            '    "appid" "1694430"',
            '    "installdir" "Dynamic Dungeons Editor"',
            ('    "buildid" "'+$Build+'"'),
            '}'
        )|Set-Content -LiteralPath (Join-Path $steamapps 'appmanifest_1694430.acf') -Encoding ASCII
    }
    $assembly=Join-Path $root 'Dynamic Dungeons Editor_Data\Managed\Assembly-CSharp.dll'
    if($WrongHash){
        $s=[IO.File]::Open($assembly,[IO.FileMode]::Append,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try{$s.WriteByte(0)}finally{$s.Dispose()}
    }
    if($MissingExe){Remove-Item -LiteralPath (Join-Path $root 'Dynamic Dungeons Editor.exe') -Force}
    if($MissingAssembly){Remove-Item -LiteralPath $assembly -Force}
    $script:roots += $base
    [pscustomobject]@{Name=$Name;Base=$base;Root=$root;Config=$cfg}
}

function Get-MatrixHash([string]$Path){
    if(Test-Path -LiteralPath $Path -PathType Leaf){(Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash}else{'absent'}
}

function Invoke-MatrixCase(
    $Fixture,
    [int]$ExpectedExit,
    [switch]$Repeat,
    [switch]$ExpectedFailure,
    [switch]$AllowExistingLoader,
    [hashtable]$Preserve
){
    $log=Join-Path $env:TEMP ('ddo-matrix-'+[guid]::NewGuid().ToString('N')+'.txt')
    Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
    $saved=@{
        DDOPTIMIZER_E2E_ROOT=$env:DDOPTIMIZER_E2E_ROOT
        DDOPTIMIZER_E2E_LOG=$env:DDOPTIMIZER_E2E_LOG
        DDOPTIMIZER_E2E_REPEAT_INSTALL=$env:DDOPTIMIZER_E2E_REPEAT_INSTALL
        DDOPTIMIZER_E2E_EXPECT_FAILURE=$env:DDOPTIMIZER_E2E_EXPECT_FAILURE
        DDOPTIMIZER_E2E_ALLOW_EXISTING_LOADER=$env:DDOPTIMIZER_E2E_ALLOW_EXISTING_LOADER
        HTTP_PROXY=$env:HTTP_PROXY;HTTPS_PROXY=$env:HTTPS_PROXY;ALL_PROXY=$env:ALL_PROXY;NO_PROXY=$env:NO_PROXY
    }
    try{
        $env:DDOPTIMIZER_E2E_ROOT=$Fixture.Root
        $env:DDOPTIMIZER_E2E_LOG=$log
        $env:DDOPTIMIZER_E2E_REPEAT_INSTALL=if($Repeat){'1'}else{$null}
        $env:DDOPTIMIZER_E2E_EXPECT_FAILURE=if($ExpectedFailure){'1'}else{$null}
        $env:DDOPTIMIZER_E2E_ALLOW_EXISTING_LOADER=if($AllowExistingLoader){'1'}else{$null}
        $env:HTTP_PROXY='http://127.0.0.1:9'
        $env:HTTPS_PROXY='http://127.0.0.1:9'
        $env:ALL_PROXY='http://127.0.0.1:9'
        $env:NO_PROXY=''
        $before=@{}
        if($Preserve){foreach($k in $Preserve.Keys){$before[$k]=Get-MatrixHash $Preserve[$k]}}
        $p=Start-Process -FilePath $SetupExe -ArgumentList '/offline-e2e' -PassThru -Wait -WindowStyle Hidden
        $receipt=if(Test-Path -LiteralPath $log){(Get-Content -LiteralPath $log -Raw).Trim()}else{''}
        if($p.ExitCode -ne $ExpectedExit){throw ("matrix-exit {0}: expected {1}, got {2}; {3}" -f $Fixture.Name,$ExpectedExit,$p.ExitCode,$receipt)}
        if($Preserve){
            foreach($k in $Preserve.Keys){
                $after=Get-MatrixHash $Preserve[$k]
                if($after -cne $before[$k]){throw ("matrix-preservation {0}: {1}" -f $Fixture.Name,$k)}
            }
        }
        $script:results += [pscustomobject]@{Scenario=$Fixture.Name;Exit=$p.ExitCode;Expected=$ExpectedExit;Result='PASS';Receipt=$receipt}
    } finally {
        foreach($k in $saved.Keys){
            if($null -eq $saved[$k]){Remove-Item -Path ('Env:'+$k) -ErrorAction SilentlyContinue}
            else{Set-Item -Path ('Env:'+$k) -Value $saved[$k]}
        }
        Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue
    }
}

try{
    $f=New-MatrixFixture 'steam-supported' $true
    Invoke-MatrixCase $f 0

    $f=New-MatrixFixture 'nonsteam-supported' $false '26266074' 'Portable DD\Dynamic Dungeons Editor'
    Invoke-MatrixCase $f 0

    $f=New-MatrixFixture 'nonsteam-unicode-spaces' $false '26266074' 'Портативная копия DD\Dynamic Dungeons Editor'
    Invoke-MatrixCase $f 0

    $f=New-MatrixFixture 'repeat-install-nonsteam' $false
    Invoke-MatrixCase $f 0 -Repeat

    $f=New-MatrixFixture 'steam-wrong-build-same-hash' $true '99999999'
    Invoke-MatrixCase $f 40

    $f=New-MatrixFixture 'steam-correct-build-wrong-hash' $true '26266074' 'Portable DD\Dynamic Dungeons Editor' $true
    Invoke-MatrixCase $f 40

    $f=New-MatrixFixture 'nonsteam-wrong-hash' $false '26266074' 'Portable DD\Dynamic Dungeons Editor' $true
    Invoke-MatrixCase $f 40

    $f=New-MatrixFixture 'missing-exe' $false '26266074' 'Portable DD\Dynamic Dungeons Editor' $false $true
    Invoke-MatrixCase $f 40

    $f=New-MatrixFixture 'missing-assembly' $false '26266074' 'Portable DD\Dynamic Dungeons Editor' $false $false $true
    Invoke-MatrixCase $f 40

    $f=New-MatrixFixture 'conflict-incomplete-loader' $false
    $foreign=Join-Path $f.Root 'winhttp.dll'
    [IO.File]::WriteAllText($foreign,'foreign-loader',[Text.Encoding]::ASCII)
    Invoke-MatrixCase $f 0 -ExpectedFailure -Preserve @{foreign_loader=$foreign}

    $f=New-MatrixFixture 'foreign-plugin-without-loader' $false
    $foreign=Join-Path $f.Root 'BepInEx\plugins\Foreign.dll'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $foreign))
    [IO.File]::WriteAllText($foreign,'not-an-assembly',[Text.Encoding]::ASCII)
    Invoke-MatrixCase $f 0 -ExpectedFailure -Preserve @{foreign_plugin=$foreign}

    $f=New-MatrixFixture 'preexisting-ddoptimizer-destination' $false
    $foreign=Join-Path $f.Root 'BepInEx\plugins\DDOptimizer.dll'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $foreign))
    [IO.File]::WriteAllText($foreign,'foreign-ddoptimizer',[Text.Encoding]::ASCII)
    Invoke-MatrixCase $f 0 -ExpectedFailure -Preserve @{foreign_ddoptimizer=$foreign}

    $f=New-MatrixFixture 'oversized-config-rejected' $false
    $bytes=New-Object byte[] (1048577)
    for($i=0;$i -lt $bytes.Length;$i++){$bytes[$i]=65}
    [IO.File]::WriteAllBytes($f.Config,$bytes)
    Invoke-MatrixCase $f 0 -ExpectedFailure -Preserve @{oversized_config=$f.Config}

    $f=New-MatrixFixture 'shared-pinned-bepinex-foreign-plugin' $false
    Expand-Archive -LiteralPath $BepInExZip -DestinationPath $f.Root
    $foreign=Join-Path $f.Root 'BepInEx\plugins\ForeignHarmony.dll'
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $foreign))
    Copy-Item -LiteralPath (Join-Path $f.Root 'BepInEx\core\0Harmony.dll') -Destination $foreign
    Invoke-MatrixCase $f 0 -AllowExistingLoader -Preserve @{
        foreign_plugin=$foreign
        loader_winhttp=(Join-Path $f.Root 'winhttp.dll')
        loader_core=(Join-Path $f.Root 'BepInEx\core\BepInEx.dll')
    }

    $script:results|Format-Table -AutoSize
    $out=Join-Path $env:RUNNER_TEMP 'DDOptimizer-GUI-Matrix.json'
    $script:results|ConvertTo-Json -Depth 4|Set-Content -LiteralPath $out -Encoding UTF8
    Write-Host ('MATRIX_RESULT=PASS;COUNT='+$script:results.Count)
    Write-Host ('MATRIX_JSON='+$out)
} finally {
    foreach($root in $script:roots){
        if($root -and (Test-Path -LiteralPath $root)){
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
