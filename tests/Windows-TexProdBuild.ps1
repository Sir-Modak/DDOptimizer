[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$repo=Split-Path -Parent $PSScriptRoot
$work=New-DDWorkDirectory
$r=[ordered]@{Revision=$env:GITHUB_SHA;Status='incomplete';EditorLaunched=$false;InstallationModified=$false;Stage='guards'}
try{
 Assert-DDWindows
 if($env:GITHUB_REF -cne 'refs/heads/experiment/static-texture-memory' -or $env:COMPUTERNAME -ine 'DESKTOP-CR6BKMP' -or $env:GITHUB_RUN_ATTEMPT -ne '1'){throw 'tex-prod-build-guard'}
 $i=Find-DDInstallation
 $group=Get-DDSafePath (Join-Path ([IO.Path]::GetTempPath()) 'ddoptimizer-tex-prepared-49163052981') 'group.tsv'
 if((Get-DDHash $group) -cne '60B0F2B03151D81299D2D46C5271A37FABE69CBC8742E4D33A726AF01415DBC8'){throw 'tex-prod-stock'}
 $csc=Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
 $fixture=Join-Path $work 'StaticTextureFixture.exe'
 $d=@(& $csc /nologo /target:exe /optimize+ ('/out:'+$fixture) (Join-Path $repo 'src/StaticTexturePolicy.cs') (Join-Path $PSScriptRoot 'StaticTextureFixture.cs') 2>&1)
 if($LASTEXITCODE -ne 0){$r.Codes=@([regex]::Matches(($d -join ' '),'\bCS\d{4}\b')|ForEach-Object Value);throw 'tex-prod-fixture-compile'}
 $r.Fixture=(& $fixture $group $i.Root|Out-String).Trim()
 if($LASTEXITCODE -ne 0 -or $r.Fixture -cne 'TEX_PRODUCT_FIXTURE_PASS 78'){throw 'tex-prod-fixture'}
 $r.Stage='runtime-build'
 $bep=Join-Path $work $script:DDDependencies.BepInExName
 Get-DDArchive $bep $script:DDDependencies.BepInExUrl $script:DDDependencies.BepInExHash SHA256
 $build=Join-Path $work 'build'
 & (Join-Path $repo 'scripts/Build.ps1') -GameRoot $i.Root -BepInExZip $bep -OutputDirectory $build -VerifyReproducible
 $meta=Get-Content -LiteralPath (Join-Path $build 'build.json') -Raw|ConvertFrom-Json
 $runtime=Join-Path $build 'DDOptimizer.dll'
 $hash=Get-DDHash $runtime
 if($meta.Version -cne '0.2.6' -or $meta.PluginSHA256 -cne $hash -or $meta.MatchingBuilds -ne 2){throw 'tex-prod-build-identity'}
 $r.RuntimeSHA256=$hash
 $r.Stage='setup'
 $setupSource=Join-Path $work 'DDOptimizerSetup.cs'
 $preset=Join-Path $work 'UserPreset.ps1'
 foreach($pair in @(@('installer/DDOptimizerSetup.cs',$setupSource),@('installer/payload/UserPreset.ps1',$preset))){
  $source=[IO.File]::ReadAllText((Join-Path $repo $pair[0]))
  if([regex]::Matches($source,'__TEX_PRODUCT_RUNTIME_SHA256__').Count -ne 1){throw 'tex-prod-package-pin'}
  [IO.File]::WriteAllText($pair[1],$source.Replace('__TEX_PRODUCT_RUNTIME_SHA256__',$hash),[Text.UTF8Encoding]::new($true))
 }
 $package=Join-Path $work 'package';[void][IO.Directory]::CreateDirectory($package)
 $exe=Join-Path $package 'DDOptimizer-Setup.exe'
 $args=@('/nologo','/target:winexe','/platform:x64','/optimize+','/debug-','/warn:4',('/win32manifest:'+(Join-Path $repo 'installer/app.manifest')),
 '/reference:System.dll','/reference:System.Core.dll','/reference:System.Drawing.dll','/reference:System.Windows.Forms.dll',
 '/reference:System.IO.Compression.dll','/reference:System.IO.Compression.FileSystem.dll','/reference:System.Web.Extensions.dll',('/out:'+$exe))
 $resources=[ordered]@{'DDOptimizer.dll'=$runtime;'build.json'=(Join-Path $build 'build.json');'Common.ps1'=(Join-Path $repo 'installer/payload/Common.ps1');'Dependencies.psd1'=(Join-Path $repo 'installer/payload/Dependencies.psd1');'LoaderFiles.json'=(Join-Path $repo 'scripts/LoaderFiles.json');'Deployment.ps1'=(Join-Path $repo 'scripts/Deployment.ps1');'UserPreset.ps1'=$preset;'TestPresetParser.ps1'=(Join-Path $repo 'installer/payload/Test-PresetParser.ps1');'InstallUserPreset.ps1'=(Join-Path $repo 'scripts/Install-UserPreset.ps1');'UpdateUserPreset.ps1'=(Join-Path $repo 'scripts/Update-UserPreset.ps1');'RestoreUserPreset.ps1'=(Join-Path $repo 'scripts/Restore-UserPreset.ps1');'Uninstall.ps1'=(Join-Path $repo 'scripts/Uninstall.ps1');'BepInEx.zip'=$bep}
 foreach($k in $resources.Keys){$args+=('/resource:'+$resources[$k]+',DDOptimizer.Payload.'+$k)}
 $diag=@(& $csc @args (Join-Path $repo 'installer/UpdateSource.cs') $setupSource 2>&1)
 if($LASTEXITCODE -ne 0){$r.Codes=@([regex]::Matches(($diag -join ' '),'\bCS\d{4}\b')|ForEach-Object Value);throw 'tex-prod-setup-compile'}
 $r.SetupSHA256=Get-DDHash $exe
 $r.Stage='fixture-install-upgrade-uninstall'
 $accepted=Join-Path $work 'accepted.dll';$installed=Get-DDSafePath $i.Root $script:DDPlugin
 if((Get-DDHash $installed) -cne '015B7D1BA8EFBFEF73D90D02BD6A0262DC64DB8829AAEAF53D58CE1F30BFDB22'){throw 'tex-prod-public-runtime'}
 [IO.File]::Copy($installed,$accepted,$false)
 & (Join-Path $PSScriptRoot 'Windows-026LocalE2E.ps1') -SetupExe $exe -BepInExZip $bep -ExpectedRuntimeHash $hash -AcceptedRuntime $accepted
 $r.FixtureInstall='PASS'
 $r.Stage='package'
 Copy-Item -LiteralPath $bep -Destination $package
 Copy-Item -LiteralPath (Join-Path $repo 'installer/README.txt') -Destination $package
 @('DDOptimizer-Setup.exe SHA256 '+$r.SetupSHA256,$script:DDDependencies.BepInExName+' SHA256 '+$script:DDDependencies.BepInExHash)|Set-Content -LiteralPath (Join-Path $package 'SHA256.txt') -Encoding UTF8
 [void][IO.Directory]::CreateDirectory($OutputDirectory)
 $zip=Join-Path $OutputDirectory 'DDOptimizer-0.2.6-TEX-PROD-Candidate.zip'
 Compress-Archive -LiteralPath (Join-Path $package 'DDOptimizer-Setup.exe'),(Join-Path $package $script:DDDependencies.BepInExName),(Join-Path $package 'README.txt'),(Join-Path $package 'SHA256.txt') -DestinationPath $zip -CompressionLevel Optimal
 $r.PackageSHA256=Get-DDHash $zip
 Copy-Item -LiteralPath $runtime,(Join-Path $build 'build.json') -Destination $OutputDirectory
 $dest=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prod-'+$env:GITHUB_RUN_ID)
 if(Test-Path -LiteralPath $dest){throw 'tex-prod-prepared-conflict'}
 [void][IO.Directory]::CreateDirectory($dest)
 Copy-Item -LiteralPath $runtime,(Join-Path $build 'build.json'),$exe,$bep,$accepted -Destination $dest
 $r.PreparedRun=$env:GITHUB_RUN_ID
 $r.Status='candidate-built';$r.Stage='complete'
}catch{
 $r.Reason=if($_.Exception.Message -cmatch '^tex-prod-[a-z-]+$'){$_.Exception.Message}else{($_.Exception.GetType().Name)}
 if($_.Exception.Message -match '^Compilation failed\. Compiler diagnostics: [A-Z0-9, ]+$'){$r.CompileError=$_.Exception.Message}
 $r.FailureLine=$_.InvocationInfo.ScriptLineNumber
}finally{
 Remove-Item -LiteralPath $work -Recurse -Force
 Write-Output ('TEX_PRODUCT_BUILD '+($r|ConvertTo-Json -Depth 6 -Compress))
}
if($r.Status -cne 'candidate-built'){throw 'tex-prod-build-incomplete'}
