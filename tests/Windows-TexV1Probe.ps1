[CmdletBinding()]
param([switch]$RetainForLive)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$r=[ordered]@{Schema=1;Status='incomplete';Stage='guards';Revision=$env:GITHUB_SHA;EditorLaunched=$false;InstallationModified=$false;ProfileModified=$false}
$work=$null
try{
    Assert-DDWindows
    if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_REF -cne 'refs/heads/experiment/static-texture-memory' -or $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not [Environment]::UserInteractive){throw 'tex-compile-authorization'}
    $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
    if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'tex-elevated'}
    $i=Find-DDInstallation
    $root=$i.Root
    if($i.GameHash -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or (Get-DDLoaderState $root) -ne 'Pinned'){throw 'tex-compile-binding'}
    $r.Stage='compile'
    $work=New-DDWorkDirectory
    $csc=Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    if(-not(Test-Path -LiteralPath $csc -PathType Leaf)){throw 'tex-csc-missing'}
    $refs=@('mscorlib.dll','System.dll','System.Core.dll','netstandard.dll','UnityEngine.dll','UnityEngine.CoreModule.dll','UnityEngine.IMGUIModule.dll','UnityEngine.UI.dll','UnityEngine.UIModule.dll','UnityEngine.AnimationModule.dll')|ForEach-Object{Get-DDSafePath $root ($script:DDManaged+'/'+$_)}
    $refs+=@((Get-DDSafePath $root 'BepInEx/core/BepInEx.dll'),(Get-DDSafePath $root 'BepInEx/core/0Harmony.dll'),$i.Assembly)
    $r.ReferenceHashes=[ordered]@{}
    foreach($ref in $refs){if(-not(Test-Path -LiteralPath $ref -PathType Leaf)){throw 'tex-reference-missing'};$r.ReferenceHashes[[IO.Path]::GetFileName($ref)]=Get-DDHash $ref}
    $out=Join-Path $work 'DDScenario.dll'
    $source=Join-Path $PSScriptRoot 'TexV1Probe.cs'
    $r.SourceSHA256=Get-DDHash $source
    $policy=Join-Path $PSScriptRoot 'TexV1Policy.cs'
    $r.PolicySHA256=Get-DDHash $policy
    $fixture=Join-Path $work 'TexV1PolicyFixture.exe'
    $fixtureDiag=@(& $csc /nologo /target:exe /platform:anycpu /optimize+ ('/out:'+$fixture) $policy 2>&1)
    if($LASTEXITCODE -ne 0){$r.FixtureCompileCodes=@([regex]::Matches(($fixtureDiag -join ' '),'\bCS\d{4}\b')|ForEach-Object Value);throw 'tex-fixture-compile'}
    $fixtureResult=@(& $fixture 2>&1)
    if($LASTEXITCODE -ne 0 -or ($fixtureResult -join ' ') -cne 'TEX_POLICY_PASS 26'){throw 'tex-fixture-failed'}
    $r.Fixture='26 PASS'
    $args=@('/nologo','/noconfig','/nostdlib+','/target:library','/platform:anycpu','/optimize+','/debug-',('/out:'+$out))
    $args+=@($refs|ForEach-Object{'/reference:'+$_})
    $diag=@(& $csc @args $source $policy 2>&1)
    $exitCode=$LASTEXITCODE
    $r.CompileCodes=@([regex]::Matches(($diag -join ' '),'\bCS\d{4}\b')|ForEach-Object Value|Select-Object -Unique)
    $r.CompileLocations=@([regex]::Matches(($diag -join ' '),'TexV1Probe\.cs\(\d+,\d+\):\s*(?:error|warning)\s+CS\d{4}'))
    # Emit only line/code, never compiler paths or arbitrary text.
    $r.CompileLocations=@($r.CompileLocations|ForEach-Object {$_.Value})
    if($exitCode -ne 0 -or -not(Test-Path -LiteralPath $out -PathType Leaf)){throw 'tex-observer-compile'}
    $r.ProbeSHA256=Get-DDHash $out;$r.ProbeBytes=(Get-Item -LiteralPath $out).Length
    if($RetainForLive){
        if($env:GITHUB_RUN_ID -cnotmatch '^\d{1,20}$'){throw 'tex-prepared-run-id'}
        $dest=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prepared-'+$env:GITHUB_RUN_ID)
        Assert-DDDirectoryTree (Split-Path -Parent $dest)
        if(Test-Path -LiteralPath $dest){throw 'tex-prepared-conflict'}
        [void][IO.Directory]::CreateDirectory($dest)
        [IO.File]::Copy($out,(Join-Path $dest 'DDScenario.dll'),$false)
        if((Get-DDHash (Join-Path $dest 'DDScenario.dll')) -cne $r.ProbeSHA256){throw 'tex-prepared-copy'}
        $stock=Join-Path ([IO.Path]::GetTempPath()) 'ddoptimizer-tex-stock-49158654665'
        $stockFile=Get-DDSafePath $stock 'stock.tsv'
        if((Get-DDHash $stockFile) -cne '873F6A347189B0A0E5CA25F9FF39C71ED92C425A85FB321BDE9B996ACB2548B7'){throw 'tex-stock-identity'}
        $rows=@([IO.File]::ReadAllLines($stockFile)|Select-Object -First 8)
        if($rows.Count -ne 8){throw 'tex-stock-subset'}
        [IO.File]::WriteAllLines((Join-Path $dest 'group.tsv'),[string[]]$rows,[Text.UTF8Encoding]::new($false))
        $r.AllowlistSHA256=Get-DDHash (Join-Path $dest 'group.tsv')
        $r.StockRun='49158654665';$r.AllowlistCount=8
        $key=New-Object byte[] 32
        $rng=[Security.Cryptography.RandomNumberGenerator]::Create()
        try{$rng.GetBytes($key)}finally{$rng.Dispose()}
        [IO.File]::WriteAllBytes((Join-Path $dest 'manifest-key'),$key)
        $r.ManifestKeySHA256=Get-DDHash (Join-Path $dest 'manifest-key')
        $r.PreparedRun=$env:GITHUB_RUN_ID
        $meta=[ordered]@{SourceSHA256=$r.SourceSHA256;PolicySHA256=$r.PolicySHA256;AllowlistSHA256=$r.AllowlistSHA256;ManifestKeySHA256=$r.ManifestKeySHA256;ProbeSHA256=$r.ProbeSHA256;ReferenceHashes=$r.ReferenceHashes;Revision=$env:GITHUB_SHA}
        [IO.File]::WriteAllText((Join-Path $dest 'identity.json'),($meta|ConvertTo-Json -Depth 6 -Compress),[Text.UTF8Encoding]::new($false))
    }
    $r.Status='compiled';$r.Stage='complete'
}catch{
    $r.Reason=if($_.Exception.Message -cmatch '^tex-[a-z0-9-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name}
}finally{
    if($work){Remove-Item -LiteralPath $work -Recurse -Force}
    Write-Output ('TEX_COMPILE '+($r|ConvertTo-Json -Depth 6 -Compress))
}
if($r.Status -cne 'compiled'){throw 'tex-observer-not-compiled'}
