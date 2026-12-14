[CmdletBinding()]
param([string]$CandidateRun='49169340733',[string]$RuntimeHash='E3CF84257F66A8A9C603400A9712CA18F893889304644E627BB914F9124CF033',[string]$PreparedQA,[string]$ProbeSHA256,[switch]$CheckOnly,[switch]$Live)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../installer/payload/UserPreset.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/ReferencePlan.ps1')
$r=[ordered]@{Status='incomplete';Stage='guards';Revision=$env:GITHUB_SHA;CandidateRun=$CandidateRun;RuntimeSHA256=$RuntimeHash;EditorLaunched=$false;InstallationModified=$false;Rollback='not-required';Issues=@()}
$old='015B7D1BA8EFBFEF73D90D02BD6A0262DC64DB8829AAEAF53D58CE1F30BFDB22'
$allow='60B0F2B03151D81299D2D46C5271A37FABE69CBC8742E4D33A726AF01415DBC8'
$work=$null;$backup=$null;$changed=$false;$configChanged=$false;$lastConfig=$null
function AssertClosed {Assert-DDEditorClosed $root;if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'tex-prod-editor-active'}}
function NativeConfig([string]$mode,[string]$dir,[byte[]]$bytes){
    $parser=Join-Path $dir ('parser-'+$mode);[void][IO.Directory]::CreateDirectory($parser)
    foreach($name in @('Common.ps1','Dependencies.psd1','UserPreset.ps1')){Copy-Item -LiteralPath (Join-Path $PSScriptRoot ('../installer/payload/'+$name)) -Destination $parser}
    $source=[IO.File]::ReadAllText((Join-Path $PSScriptRoot '../installer/payload/Test-PresetParser.ps1'))
    $want=if($mode -ceq 'enabled'){'true'}else{'false'}
    $line='            foreach (object[] spec in specs)'
    if(-not $source.Contains($line)){throw 'tex-prod-parser-contract'}
    $desc='Release CPU copies of eight verified stock backgrounds. Disable stops future releases; restart restores CPU copies and is required to enable.'
    $source=$source.Replace('"0.2.1"','"0.2.6"').Replace($line,('            specs = specs.Concat(new[] { new object[] { "StaticTextures", "ReleaseStockCpuCopy", false, "'+$desc+'", '+$want+' } }).ToArray();'+[Environment]::NewLine+$line))
    [IO.File]::WriteAllText((Join-Path $parser 'Test-PresetParser.ps1'),$source,[Text.UTF8Encoding]::new($true))
    $input=Join-Path $parser 'input.cfg'
    $text=[Text.UTF8Encoding]::new($false,$true).GetString((Convert-DDPresetBytes $bytes $true)).TrimStart([char]0xFEFF)
    if($text -match '(?im)^\s*\[StaticTextures\]\s*$'){throw 'tex-prod-existing-static-config'}
    $text=$text.TrimEnd()+[Environment]::NewLine+[Environment]::NewLine+'[StaticTextures]'+[Environment]::NewLine+'ReleaseStockCpuCopy = '+$want+[Environment]::NewLine
    [IO.File]::WriteAllText($input,$text,[Text.UTF8Encoding]::new($false))
    $out=Join-Path $dir ($mode+'.cfg')
    $diag=@(& "$PSHOME/powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $parser 'Test-PresetParser.ps1') -InputFile $input -OutputFile $out -Core (Join-Path $root 'BepInEx/core') -Managed (Split-Path -Parent $i.Assembly) -Mode Diagnostic 2>&1)
    if($LASTEXITCODE -ne 0 -or -not(Test-Path -LiteralPath $out -PathType Leaf)){throw 'tex-prod-native-config'}
    Get-DDHash $out
}
try{
 Assert-DDWindows
 if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_REF -cne 'refs/heads/experiment/static-texture-memory' -or $env:COMPUTERNAME -ine 'DESKTOP-CR6BKMP' -or $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not [Environment]::UserInteractive){throw 'tex-prod-acceptance-guard'}
 $principal=[Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
 if($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){throw 'tex-prod-elevated'}
 if(([bool]$Live -eq [bool]$CheckOnly) -or ($Live -and ($env:DD_TEX_PROD_LIVE_AUTH -cne '1' -or $ProbeSHA256 -cnotmatch '^[A-F0-9]{64}$'))){throw 'tex-prod-acceptance-mode'}
 if($CandidateRun -cnotmatch '^\d{1,20}$' -or $RuntimeHash -cnotmatch '^[A-F0-9]{64}$'){throw 'tex-prod-candidate-pin'}
 $candidate=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prod-'+$CandidateRun)
 Assert-DDDirectoryTree $candidate
 $runtime=Get-DDSafePath $candidate 'DDOptimizer.dll';$bep=Get-DDSafePath $candidate $script:DDDependencies.BepInExName
 if((Get-DDHash $runtime) -cne $RuntimeHash -or (Get-DDHash $bep) -cne $script:DDDependencies.BepInExHash){throw 'tex-prod-candidate-content'}
 $build=Get-Content -LiteralPath (Get-DDSafePath $candidate 'build.json') -Raw|ConvertFrom-Json
 if($build.Version -cne '0.2.6' -or $build.PluginSHA256 -cne $RuntimeHash){throw 'tex-prod-candidate-build'}
 $gateLine=@(& (Join-Path $PSScriptRoot 'Windows-TexV1Preflight.ps1') -GateOnly|Where-Object {$_ -like 'TEX_RECEIPT *'})
 if($gateLine.Count -ne 1){throw 'tex-prod-gate'}
 $gate=$gateLine[0].Substring(12)|ConvertFrom-Json
 # Offline compile/config/owned-copy dry-run does not require the Steam client.
 # Preserve every other gate and report Steam absence as a LIVE blocker.
 $r.LiveBlockers=@($gate.LiveBlockers)
 $preparationBlockers=if($CheckOnly){@($gate.LiveBlockers|Where-Object {$_ -cne 'steam-not-unique'})}else{@($gate.LiveBlockers)}
 if($gate.Status -cne 'gate-observed' -or $preparationBlockers.Count){throw 'tex-prod-live-blocker'}
 $i=Find-DDInstallation;$root=$i.Root;$plugin=Get-DDSafePath $root $script:DDPlugin;$journal=Get-DDSafePath $root $script:DDJournal
 $cfg=Get-DDSafePath $root $script:DDPresetRelative
 $txn=Get-DDSafePath $root 'DDOptimizer-0.2-gui-preset/transaction.json'
 $before=Read-DDPresetBytes $cfg;$oldJournal=Get-DDHash $journal;$txnHash=Get-DDHash $txn;$original=Read-DDJournal $root
 if($original.PluginSHA256 -cne $old -or (Get-DDHash $plugin) -cne $old -or $before.Hash -cne $gate.CfgSHA256 -or $oldJournal -cne $gate.JournalSHA256){throw 'tex-prod-original'}
 $stock=Get-DDSafePath (Join-Path ([IO.Path]::GetTempPath()) 'ddoptimizer-tex-prepared-49163052981') 'group.tsv'
 if((Get-DDHash $stock) -cne $allow){throw 'tex-prod-stock'}
 $work=New-DDWorkDirectory
 if($CheckOnly){
    # Reuse the already verified 12-record Steam stock.tsv (no depot rescan).
    # Report only portable hashes/dimensions, NEVER user paths or file names.
    $stockIndex=Join-Path ([IO.Path]::GetTempPath()) 'ddoptimizer-tex-stock-49158654665/stock.tsv'
    $r.StockExtraStatus='source-missing'
    if(Test-Path -LiteralPath $stockIndex -PathType Leaf){
        if((Get-DDHash $stockIndex) -cne '873F6A347189B0A0E5CA25F9FF39C71ED92C425A85FB321BDE9B996ACB2548B7'){throw 'tex-stock-index-hash'}
        $originalRows=[IO.File]::ReadAllLines($stockIndex,[Text.Encoding]::UTF8)
        if($originalRows.Length -ne 12){throw 'tex-stock-index-count'}
        $stockPrefix=[IO.Path]::GetFullPath((Join-Path $root 'dlc/1695440/Default - Backgrounds'))+[IO.Path]::DirectorySeparatorChar
        $extraRows=@()
        foreach($row in @($originalRows|Select-Object -Skip 8)){
            $a=$row.Split([char]9)
            if($a.Length -ne 12 -or $a[0] -cnotmatch '^stock-(09|10|11|12)    $r.Stage='compile-observer'
    $source=Join-Path $PSScriptRoot 'TexProdProbe.cs';$policy=Join-Path $PSScriptRoot 'TexV1Policy.cs'
    if([IO.File]::ReadAllText($source) -match '\.Apply\s*\('){throw 'tex-prod-observer-mutates'}
    $refs=@('mscorlib.dll','System.dll','System.Core.dll','netstandard.dll','UnityEngine.dll','UnityEngine.CoreModule.dll','UnityEngine.IMGUIModule.dll','UnityEngine.UI.dll','UnityEngine.UIModule.dll','UnityEngine.AnimationModule.dll')|ForEach-Object{Get-DDSafePath $root ($script:DDManaged+'/'+$_)}
    $refs+=@((Get-DDSafePath $root 'BepInEx/core/BepInEx.dll'),(Get-DDSafePath $root 'BepInEx/core/0Harmony.dll'),$i.Assembly)
    $refHashes=[ordered]@{};foreach($p in $refs){$refHashes[[IO.Path]::GetFileName($p)]=Get-DDHash $p}
    $out=Join-Path $work 'DDScenario.dll';$csc=Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    $args=@('/nologo','/noconfig','/nostdlib+','/target:library','/platform:anycpu','/optimize+','/debug-',('/out:'+$out))
    $args+=@($refs|ForEach-Object{'/reference:'+$_})
    $diag=@(& $csc @args $source $policy 2>&1)
    $r.Codes=@([regex]::Matches(($diag -join ' '),'TexProdProbe\.cs\(\d+,\d+\):\s*(?:error|warning)\s+CS\d{4}')|ForEach-Object Value)
    if($LASTEXITCODE -ne 0 -or -not(Test-Path -LiteralPath $out -PathType Leaf)){throw 'tex-prod-observer-compile'}
    $dest=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prod-qa-'+$env:GITHUB_RUN_ID)
    if(Test-Path -LiteralPath $dest){throw 'tex-prod-qa-conflict'}
    [void][IO.Directory]::CreateDirectory($dest)
    [IO.File]::Copy($out,(Join-Path $dest 'DDScenario.dll'),$false)
    [IO.File]::Copy($stock,(Join-Path $dest 'group.tsv'),$false)
    $key=New-Object byte[] 32;$rng=[Security.Cryptography.RandomNumberGenerator]::Create()
    try{$rng.GetBytes($key)}finally{$rng.Dispose()}
    [IO.File]::WriteAllBytes((Join-Path $dest 'manifest-key'),$key)
    $r.Stage='config-native'
    $configs=[ordered]@{}
    foreach($mode in @('enabled','disabled')){
        $configs[$mode]=NativeConfig $mode $work $before.Bytes
        [IO.File]::Copy((Join-Path $work ($mode+'.cfg')),(Join-Path $dest ($mode+'.cfg')),$false)
    }
    $identity=[ordered]@{RuntimeSHA256=$RuntimeHash;CandidateRun=$CandidateRun;SourceSHA256=Get-DDHash $source;PolicySHA256=Get-DDHash $policy;ProbeSHA256=Get-DDHash $out;ReferenceHashes=$refHashes;AllowlistSHA256=$allow;ManifestKeySHA256=Get-DDHash (Join-Path $dest 'manifest-key');ConfigSHA256=$configs;OriginalCfgSHA256=$before.Hash;OriginalJournalSHA256=$oldJournal;OriginalTxnSHA256=$txnHash}
    [IO.File]::WriteAllText((Join-Path $dest 'identity.json'),($identity|ConvertTo-Json -Depth 6 -Compress),[Text.UTF8Encoding]::new($false))
    $r.ProbeSHA256=$identity.ProbeSHA256;$r.ConfigSHA256=$configs;$r.PreparedQA=$env:GITHUB_RUN_ID
    $r.Stage='arm-dry-run'
    & (Join-Path $PSScriptRoot 'Windows-TexProdArm.ps1') -PreparedRun $env:GITHUB_RUN_ID -RuntimeHash $RuntimeHash -CheckOnly
    $r.Status='prepared';$r.Stage='complete'
 }else{
    if($PreparedQA -cnotmatch '^\d{1,20}$'){throw 'tex-prod-qa-run'}
    $dest=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prod-qa-'+$PreparedQA)
    Assert-DDDirectoryTree $dest
    $identity=Get-Content -LiteralPath (Get-DDSafePath $dest 'identity.json') -Raw|ConvertFrom-Json
    if($identity.RuntimeSHA256 -cne $RuntimeHash -or $identity.CandidateRun -cne $CandidateRun -or $identity.ProbeSHA256 -cne $ProbeSHA256 -or
       (Get-DDHash (Get-DDSafePath $dest 'DDScenario.dll')) -cne $ProbeSHA256 -or
       $identity.SourceSHA256 -cne (Get-DDHash (Join-Path $PSScriptRoot 'TexProdProbe.cs')) -or
       $identity.OriginalCfgSHA256 -cne $before.Hash -or $identity.OriginalJournalSHA256 -cne $oldJournal -or $identity.OriginalTxnSHA256 -cne $txnHash){throw 'tex-prod-prepared-identity'}
    foreach($mode in @('enabled','disabled')){if((Get-DDHash (Get-DDSafePath $dest ($mode+'.cfg'))) -cne $identity.ConfigSHA256.$mode){throw 'tex-prod-config-pin'}}
    $r.Stage='temporary-upgrade'
    $loader=Expand-DDLoader $work $bep
    $lock=Enter-DDDeploymentLock $root
    try{
        AssertClosed
        if((Get-DDHash $plugin) -cne $old -or (Get-DDHash $journal) -cne $oldJournal -or (Get-DDHash $cfg) -cne $before.Hash -or (Get-DDHash $txn) -cne $txnHash -or (Test-DDOtherExtensions $root)){throw 'tex-prod-race'}
        $backup=Get-DDSafePath $root ('DDOptimizer-0.2-tex-prod-recovery-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($backup)
        [IO.File]::Copy($plugin,(Join-Path $backup 'original.dll'),$false)
        [IO.File]::Copy($journal,(Join-Path $backup 'original.json'),$false)
        Write-DDPresetNew (Join-Path $backup 'original.cfg') $before.Bytes
        if((Get-DDHash (Join-Path $backup 'original.dll')) -cne $old -or (Get-DDHash (Join-Path $backup 'original.json')) -cne $oldJournal -or (Get-DDHash (Join-Path $backup 'original.cfg')) -cne $before.Hash){throw 'tex-prod-backup'}
        $changed=$true;$r.InstallationModified=$true
        Undo-DDInstall $root
        Invoke-DDInstall $root $runtime $loader $RuntimeHash
        if((Read-DDJournal $root).PluginSHA256 -cne $RuntimeHash -or (Get-DDHash $plugin) -cne $RuntimeHash -or (Get-DDLoaderState $root) -cne 'Pinned' -or (Read-DDJournal $root).OwnsLoader -ne $original.OwnsLoader){throw 'tex-prod-upgrade'}
    }finally{$lock.Dispose()}
    $armReceipts=@{}
    foreach($mode in @('enabled','disabled')){
        $r.Stage='arm-'+$mode
        $lock=Enter-DDDeploymentLock $root
        try{
            AssertClosed
            $current=Read-DDPresetBytes $cfg
            if($null -eq $lastConfig){if($current.Hash -cne $before.Hash){throw 'tex-prod-config-race'}}
            elseif(-not(Test-DDPresetRuntimeEquivalent $current.Bytes $lastConfig)){throw 'tex-prod-config-race'}
            $lastConfig=[IO.File]::ReadAllBytes((Get-DDSafePath $dest ($mode+'.cfg')))
            $configChanged=$true
            Set-DDPresetExact $root @{Dir=$backup} $current.Hash $lastConfig $false
        }finally{$lock.Dispose()}
        $r.EditorLaunched=$true
        $lines=@(& (Join-Path $PSScriptRoot 'Windows-TexProdArm.ps1') -PreparedRun $PreparedQA -ProbeSHA256 $ProbeSHA256 -RuntimeHash $RuntimeHash -Mode $mode -Live | ForEach-Object { Write-Host $_; $_ })
        $line=@($lines|Where-Object {$_ -like 'TEX_LIVE_RECEIPT *'})
        if($line.Count -ne 1){throw 'tex-prod-arm-receipt'}
        $armReceipts[$mode]=$line[0].Substring(17)|ConvertFrom-Json
    }
    $e=$armReceipts.enabled.Signals;$d=$armReceipts.disabled.Signals
    $r.MemoryComparable=($e.'manifest-count' -ceq $d.'manifest-count' -and $e.manifest -ceq $d.manifest -and
       $e.'memory-quality' -like 'qualified *' -and $d.'memory-quality' -like 'qualified *' -and
       ($e.'ready-sanity' -split ' ')[-1] -ceq ($d.'ready-sanity' -split ' ')[-1] -and
       ($e.'ready-sanity' -split ' ')[-2] -ceq ($d.'ready-sanity' -split ' ')[-2])
    $r.Status='observed';$r.Stage='complete'
 }
}catch{$r.Reason=if($_.Exception.Message -cmatch '^tex-[a-z0-9-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name};$r.FailureLine=$_.InvocationInfo.ScriptLineNumber}
finally{
 if($changed){
    try{
        AssertClosed
        if(Test-DDOtherExtensions $root){throw 'tex-prod-rollback-extension-conflict'}
        $lock=Enter-DDDeploymentLock $root
        try{
            $journalExists=Test-Path -LiteralPath $journal -PathType Leaf;$pluginExists=Test-Path -LiteralPath $plugin -PathType Leaf
            if($journalExists -ne $pluginExists){throw 'tex-prod-rollback-partial'}
            if($journalExists){
                $j=Read-DDJournal $root;$h=Get-DDHash $plugin
                if($j.PluginSHA256 -cne $h){throw 'tex-prod-rollback-conflict'}
                if($h -ceq $RuntimeHash){Undo-DDInstall $root}elseif($h -cne $old){throw 'tex-prod-rollback-conflict'}
            }
            if(-not(Test-Path -LiteralPath $journal) -and -not(Test-Path -LiteralPath $plugin)){Invoke-DDInstall $root (Join-Path $backup 'original.dll') $loader $old}
            if($configChanged){
                $current=Read-DDPresetBytes $cfg
                if($current.Hash -cne $before.Hash){
                    if($null -eq $lastConfig -or -not(Test-DDPresetRuntimeEquivalent $current.Bytes $lastConfig)){throw 'tex-prod-rollback-config-concurrent'}
                    Set-DDPresetExact $root @{Dir=$backup} $current.Hash $before.Bytes $false
                }
            }
            $restored=Read-DDJournal $root
            if((Get-DDHash $plugin) -cne $old -or $restored.PluginSHA256 -cne $old -or $restored.OwnsLoader -ne $original.OwnsLoader -or (Get-DDLoaderState $root) -cne 'Pinned' -or (Get-DDHash $cfg) -cne $before.Hash -or (Get-DDHash $txn) -cne $txnHash){throw 'tex-prod-rollback-postcheck'}
            $r.Rollback='restored-025-runtime-cfg-preset'
            Assert-DDDirectoryTree $backup
            $items=@(Get-ChildItem -LiteralPath $backup -Force)
            if(@($items|Where-Object {$_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $_.Name -cnotin @('original.dll','original.json','original.cfg')}).Count){throw 'tex-prod-backup-conflict'}
            foreach($item in $items){[IO.File]::Delete($item.FullName)};[IO.Directory]::Delete($backup)
        }finally{$lock.Dispose()}
    }catch{$r.Rollback='unverified-backup-retained';$r.Issues+=@('rollback-incomplete')}
 }
 if($work){Remove-Item -LiteralPath $work -Recurse -Force}
 if($r.Status -ceq 'observed' -and $r.Rollback -ceq 'restored-025-runtime-cfg-preset' -and -not $r.Issues.Count){$r.Status='product-functional'}
 elseif($r.Status -ceq 'observed'){$r.Status='incomplete'}
 Write-Output ('TEX_PRODUCT_ACCEPTANCE '+($r|ConvertTo-Json -Depth 6 -Compress))
}
if($r.Status -cnotin @('prepared','product-functional')){throw 'tex-prod-acceptance-incomplete'}
 -or
               $a[1] -cne 'background' -or $a[2] -cne 'DLC' -or
               $a[10] -cnotmatch '^[A-F0-9]{64}    $r.Stage='compile-observer'
    $source=Join-Path $PSScriptRoot 'TexProdProbe.cs';$policy=Join-Path $PSScriptRoot 'TexV1Policy.cs'
    if([IO.File]::ReadAllText($source) -match '\.Apply\s*\('){throw 'tex-prod-observer-mutates'}
    $refs=@('mscorlib.dll','System.dll','System.Core.dll','netstandard.dll','UnityEngine.dll','UnityEngine.CoreModule.dll','UnityEngine.IMGUIModule.dll','UnityEngine.UI.dll','UnityEngine.UIModule.dll','UnityEngine.AnimationModule.dll')|ForEach-Object{Get-DDSafePath $root ($script:DDManaged+'/'+$_)}
    $refs+=@((Get-DDSafePath $root 'BepInEx/core/BepInEx.dll'),(Get-DDSafePath $root 'BepInEx/core/0Harmony.dll'),$i.Assembly)
    $refHashes=[ordered]@{};foreach($p in $refs){$refHashes[[IO.Path]::GetFileName($p)]=Get-DDHash $p}
    $out=Join-Path $work 'DDScenario.dll';$csc=Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    $args=@('/nologo','/noconfig','/nostdlib+','/target:library','/platform:anycpu','/optimize+','/debug-',('/out:'+$out))
    $args+=@($refs|ForEach-Object{'/reference:'+$_})
    $diag=@(& $csc @args $source $policy 2>&1)
    $r.Codes=@([regex]::Matches(($diag -join ' '),'TexProdProbe\.cs\(\d+,\d+\):\s*(?:error|warning)\s+CS\d{4}')|ForEach-Object Value)
    if($LASTEXITCODE -ne 0 -or -not(Test-Path -LiteralPath $out -PathType Leaf)){throw 'tex-prod-observer-compile'}
    $dest=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prod-qa-'+$env:GITHUB_RUN_ID)
    if(Test-Path -LiteralPath $dest){throw 'tex-prod-qa-conflict'}
    [void][IO.Directory]::CreateDirectory($dest)
    [IO.File]::Copy($out,(Join-Path $dest 'DDScenario.dll'),$false)
    [IO.File]::Copy($stock,(Join-Path $dest 'group.tsv'),$false)
    $key=New-Object byte[] 32;$rng=[Security.Cryptography.RandomNumberGenerator]::Create()
    try{$rng.GetBytes($key)}finally{$rng.Dispose()}
    [IO.File]::WriteAllBytes((Join-Path $dest 'manifest-key'),$key)
    $r.Stage='config-native'
    $configs=[ordered]@{}
    foreach($mode in @('enabled','disabled')){
        $configs[$mode]=NativeConfig $mode $work $before.Bytes
        [IO.File]::Copy((Join-Path $work ($mode+'.cfg')),(Join-Path $dest ($mode+'.cfg')),$false)
    }
    $identity=[ordered]@{RuntimeSHA256=$RuntimeHash;CandidateRun=$CandidateRun;SourceSHA256=Get-DDHash $source;PolicySHA256=Get-DDHash $policy;ProbeSHA256=Get-DDHash $out;ReferenceHashes=$refHashes;AllowlistSHA256=$allow;ManifestKeySHA256=Get-DDHash (Join-Path $dest 'manifest-key');ConfigSHA256=$configs;OriginalCfgSHA256=$before.Hash;OriginalJournalSHA256=$oldJournal;OriginalTxnSHA256=$txnHash}
    [IO.File]::WriteAllText((Join-Path $dest 'identity.json'),($identity|ConvertTo-Json -Depth 6 -Compress),[Text.UTF8Encoding]::new($false))
    $r.ProbeSHA256=$identity.ProbeSHA256;$r.ConfigSHA256=$configs;$r.PreparedQA=$env:GITHUB_RUN_ID
    $r.Stage='arm-dry-run'
    & (Join-Path $PSScriptRoot 'Windows-TexProdArm.ps1') -PreparedRun $env:GITHUB_RUN_ID -RuntimeHash $RuntimeHash -CheckOnly
    $r.Status='prepared';$r.Stage='complete'
 }else{
    if($PreparedQA -cnotmatch '^\d{1,20}$'){throw 'tex-prod-qa-run'}
    $dest=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prod-qa-'+$PreparedQA)
    Assert-DDDirectoryTree $dest
    $identity=Get-Content -LiteralPath (Get-DDSafePath $dest 'identity.json') -Raw|ConvertFrom-Json
    if($identity.RuntimeSHA256 -cne $RuntimeHash -or $identity.CandidateRun -cne $CandidateRun -or $identity.ProbeSHA256 -cne $ProbeSHA256 -or
       (Get-DDHash (Get-DDSafePath $dest 'DDScenario.dll')) -cne $ProbeSHA256 -or
       $identity.SourceSHA256 -cne (Get-DDHash (Join-Path $PSScriptRoot 'TexProdProbe.cs')) -or
       $identity.OriginalCfgSHA256 -cne $before.Hash -or $identity.OriginalJournalSHA256 -cne $oldJournal -or $identity.OriginalTxnSHA256 -cne $txnHash){throw 'tex-prod-prepared-identity'}
    foreach($mode in @('enabled','disabled')){if((Get-DDHash (Get-DDSafePath $dest ($mode+'.cfg'))) -cne $identity.ConfigSHA256.$mode){throw 'tex-prod-config-pin'}}
    $r.Stage='temporary-upgrade'
    $loader=Expand-DDLoader $work $bep
    $lock=Enter-DDDeploymentLock $root
    try{
        AssertClosed
        if((Get-DDHash $plugin) -cne $old -or (Get-DDHash $journal) -cne $oldJournal -or (Get-DDHash $cfg) -cne $before.Hash -or (Get-DDHash $txn) -cne $txnHash -or (Test-DDOtherExtensions $root)){throw 'tex-prod-race'}
        $backup=Get-DDSafePath $root ('DDOptimizer-0.2-tex-prod-recovery-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($backup)
        [IO.File]::Copy($plugin,(Join-Path $backup 'original.dll'),$false)
        [IO.File]::Copy($journal,(Join-Path $backup 'original.json'),$false)
        Write-DDPresetNew (Join-Path $backup 'original.cfg') $before.Bytes
        if((Get-DDHash (Join-Path $backup 'original.dll')) -cne $old -or (Get-DDHash (Join-Path $backup 'original.json')) -cne $oldJournal -or (Get-DDHash (Join-Path $backup 'original.cfg')) -cne $before.Hash){throw 'tex-prod-backup'}
        $changed=$true;$r.InstallationModified=$true
        Undo-DDInstall $root
        Invoke-DDInstall $root $runtime $loader $RuntimeHash
        if((Read-DDJournal $root).PluginSHA256 -cne $RuntimeHash -or (Get-DDHash $plugin) -cne $RuntimeHash -or (Get-DDLoaderState $root) -cne 'Pinned' -or (Read-DDJournal $root).OwnsLoader -ne $original.OwnsLoader){throw 'tex-prod-upgrade'}
    }finally{$lock.Dispose()}
    $armReceipts=@{}
    foreach($mode in @('enabled','disabled')){
        $r.Stage='arm-'+$mode
        $lock=Enter-DDDeploymentLock $root
        try{
            AssertClosed
            $current=Read-DDPresetBytes $cfg
            if($null -eq $lastConfig){if($current.Hash -cne $before.Hash){throw 'tex-prod-config-race'}}
            elseif(-not(Test-DDPresetRuntimeEquivalent $current.Bytes $lastConfig)){throw 'tex-prod-config-race'}
            $lastConfig=[IO.File]::ReadAllBytes((Get-DDSafePath $dest ($mode+'.cfg')))
            $configChanged=$true
            Set-DDPresetExact $root @{Dir=$backup} $current.Hash $lastConfig $false
        }finally{$lock.Dispose()}
        $r.EditorLaunched=$true
        $lines=@(& (Join-Path $PSScriptRoot 'Windows-TexProdArm.ps1') -PreparedRun $PreparedQA -ProbeSHA256 $ProbeSHA256 -RuntimeHash $RuntimeHash -Mode $mode -Live | ForEach-Object { Write-Host $_; $_ })
        $line=@($lines|Where-Object {$_ -like 'TEX_LIVE_RECEIPT *'})
        if($line.Count -ne 1){throw 'tex-prod-arm-receipt'}
        $armReceipts[$mode]=$line[0].Substring(17)|ConvertFrom-Json
    }
    $e=$armReceipts.enabled.Signals;$d=$armReceipts.disabled.Signals
    $r.MemoryComparable=($e.'manifest-count' -ceq $d.'manifest-count' -and $e.manifest -ceq $d.manifest -and
       $e.'memory-quality' -like 'qualified *' -and $d.'memory-quality' -like 'qualified *' -and
       ($e.'ready-sanity' -split ' ')[-1] -ceq ($d.'ready-sanity' -split ' ')[-1] -and
       ($e.'ready-sanity' -split ' ')[-2] -ceq ($d.'ready-sanity' -split ' ')[-2])
    $r.Status='observed';$r.Stage='complete'
 }
}catch{$r.Reason=if($_.Exception.Message -cmatch '^tex-[a-z0-9-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name};$r.FailureLine=$_.InvocationInfo.ScriptLineNumber}
finally{
 if($changed){
    try{
        AssertClosed
        if(Test-DDOtherExtensions $root){throw 'tex-prod-rollback-extension-conflict'}
        $lock=Enter-DDDeploymentLock $root
        try{
            $journalExists=Test-Path -LiteralPath $journal -PathType Leaf;$pluginExists=Test-Path -LiteralPath $plugin -PathType Leaf
            if($journalExists -ne $pluginExists){throw 'tex-prod-rollback-partial'}
            if($journalExists){
                $j=Read-DDJournal $root;$h=Get-DDHash $plugin
                if($j.PluginSHA256 -cne $h){throw 'tex-prod-rollback-conflict'}
                if($h -ceq $RuntimeHash){Undo-DDInstall $root}elseif($h -cne $old){throw 'tex-prod-rollback-conflict'}
            }
            if(-not(Test-Path -LiteralPath $journal) -and -not(Test-Path -LiteralPath $plugin)){Invoke-DDInstall $root (Join-Path $backup 'original.dll') $loader $old}
            if($configChanged){
                $current=Read-DDPresetBytes $cfg
                if($current.Hash -cne $before.Hash){
                    if($null -eq $lastConfig -or -not(Test-DDPresetRuntimeEquivalent $current.Bytes $lastConfig)){throw 'tex-prod-rollback-config-concurrent'}
                    Set-DDPresetExact $root @{Dir=$backup} $current.Hash $before.Bytes $false
                }
            }
            $restored=Read-DDJournal $root
            if((Get-DDHash $plugin) -cne $old -or $restored.PluginSHA256 -cne $old -or $restored.OwnsLoader -ne $original.OwnsLoader -or (Get-DDLoaderState $root) -cne 'Pinned' -or (Get-DDHash $cfg) -cne $before.Hash -or (Get-DDHash $txn) -cne $txnHash){throw 'tex-prod-rollback-postcheck'}
            $r.Rollback='restored-025-runtime-cfg-preset'
            Assert-DDDirectoryTree $backup
            $items=@(Get-ChildItem -LiteralPath $backup -Force)
            if(@($items|Where-Object {$_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $_.Name -cnotin @('original.dll','original.json','original.cfg')}).Count){throw 'tex-prod-backup-conflict'}
            foreach($item in $items){[IO.File]::Delete($item.FullName)};[IO.Directory]::Delete($backup)
        }finally{$lock.Dispose()}
    }catch{$r.Rollback='unverified-backup-retained';$r.Issues+=@('rollback-incomplete')}
 }
 if($work){Remove-Item -LiteralPath $work -Recurse -Force}
 if($r.Status -ceq 'observed' -and $r.Rollback -ceq 'restored-025-runtime-cfg-preset' -and -not $r.Issues.Count){$r.Status='product-functional'}
 elseif($r.Status -ceq 'observed'){$r.Status='incomplete'}
 Write-Output ('TEX_PRODUCT_ACCEPTANCE '+($r|ConvertTo-Json -Depth 6 -Compress))
}
if($r.Status -cnotin @('prepared','product-functional')){throw 'tex-prod-acceptance-incomplete'}
 -or $a[11] -cnotmatch '^1695440 '){throw 'tex-stock-extra-record'}
            $full=[IO.Path]::GetFullPath([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($a[3])))
            if(-not $full.StartsWith($stockPrefix,[StringComparison]::OrdinalIgnoreCase)){throw 'tex-stock-extra-root'}
            $name=$full.Substring($stockPrefix.Length)
            if($name.Length -eq 0 -or $name.IndexOfAny([char[]]@([char]92,[char]47,[char]58)) -ge 0){throw 'tex-stock-extra-name'}
            $f=Get-DDReferenceFile ($stockPrefix.TrimEnd([char]92,[char]47)) $name
            $fi=Get-Item -LiteralPath $f -Force
            $valid=($fi.Length -eq [long]$a[9] -and (Get-DDHash $f) -ceq $a[10])
            $ext=[IO.Path]::GetExtension($name).ToLowerInvariant()
            $sha=[Security.Cryptography.SHA1]::Create()
            try{
                $nameHash=([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(('Default - Backgrounds\'+$name).ToLowerInvariant())))).Replace('-','')
            }finally{$sha.Dispose()}
            $w=[int]$a[4];$h=[int]$a[5];$mips=0;$logical=[long]0
            $mw=$w;$mh=$h
            while($mw -gt 0 -and $mh -gt 0){
                $logical+=[long]$mw*$mh*3;$mips++
                if($mw -eq 1 -and $mh -eq 1){break}
                $mw=[Math]::Max(1,[int][Math]::Floor($mw/2))
                $mh=[Math]::Max(1,[int][Math]::Floor($mh/2))
            }
            $extraRows+=@([ordered]@{Id=$a[0];Verified=$valid;Width=$w;Height=$h;Mips=$mips;Length=[long]$a[9];Extension=$ext;NameHash=$nameHash;Hash=$a[10];LogicalBytes=$logical})
        }
        $r.StockExtras=$extraRows;$r.StockExtraStatus='verified-index'
    }
    $r.Stage='compile-observer'
    $source=Join-Path $PSScriptRoot 'TexProdProbe.cs';$policy=Join-Path $PSScriptRoot 'TexV1Policy.cs'
    if([IO.File]::ReadAllText($source) -match '\.Apply\s*\('){throw 'tex-prod-observer-mutates'}
    $refs=@('mscorlib.dll','System.dll','System.Core.dll','netstandard.dll','UnityEngine.dll','UnityEngine.CoreModule.dll','UnityEngine.IMGUIModule.dll','UnityEngine.UI.dll','UnityEngine.UIModule.dll','UnityEngine.AnimationModule.dll')|ForEach-Object{Get-DDSafePath $root ($script:DDManaged+'/'+$_)}
    $refs+=@((Get-DDSafePath $root 'BepInEx/core/BepInEx.dll'),(Get-DDSafePath $root 'BepInEx/core/0Harmony.dll'),$i.Assembly)
    $refHashes=[ordered]@{};foreach($p in $refs){$refHashes[[IO.Path]::GetFileName($p)]=Get-DDHash $p}
    $out=Join-Path $work 'DDScenario.dll';$csc=Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    $args=@('/nologo','/noconfig','/nostdlib+','/target:library','/platform:anycpu','/optimize+','/debug-',('/out:'+$out))
    $args+=@($refs|ForEach-Object{'/reference:'+$_})
    $diag=@(& $csc @args $source $policy 2>&1)
    $r.Codes=@([regex]::Matches(($diag -join ' '),'TexProdProbe\.cs\(\d+,\d+\):\s*(?:error|warning)\s+CS\d{4}')|ForEach-Object Value)
    if($LASTEXITCODE -ne 0 -or -not(Test-Path -LiteralPath $out -PathType Leaf)){throw 'tex-prod-observer-compile'}
    $dest=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prod-qa-'+$env:GITHUB_RUN_ID)
    if(Test-Path -LiteralPath $dest){throw 'tex-prod-qa-conflict'}
    [void][IO.Directory]::CreateDirectory($dest)
    [IO.File]::Copy($out,(Join-Path $dest 'DDScenario.dll'),$false)
    [IO.File]::Copy($stock,(Join-Path $dest 'group.tsv'),$false)
    $key=New-Object byte[] 32;$rng=[Security.Cryptography.RandomNumberGenerator]::Create()
    try{$rng.GetBytes($key)}finally{$rng.Dispose()}
    [IO.File]::WriteAllBytes((Join-Path $dest 'manifest-key'),$key)
    $r.Stage='config-native'
    $configs=[ordered]@{}
    foreach($mode in @('enabled','disabled')){
        $configs[$mode]=NativeConfig $mode $work $before.Bytes
        [IO.File]::Copy((Join-Path $work ($mode+'.cfg')),(Join-Path $dest ($mode+'.cfg')),$false)
    }
    $identity=[ordered]@{RuntimeSHA256=$RuntimeHash;CandidateRun=$CandidateRun;SourceSHA256=Get-DDHash $source;PolicySHA256=Get-DDHash $policy;ProbeSHA256=Get-DDHash $out;ReferenceHashes=$refHashes;AllowlistSHA256=$allow;ManifestKeySHA256=Get-DDHash (Join-Path $dest 'manifest-key');ConfigSHA256=$configs;OriginalCfgSHA256=$before.Hash;OriginalJournalSHA256=$oldJournal;OriginalTxnSHA256=$txnHash}
    [IO.File]::WriteAllText((Join-Path $dest 'identity.json'),($identity|ConvertTo-Json -Depth 6 -Compress),[Text.UTF8Encoding]::new($false))
    $r.ProbeSHA256=$identity.ProbeSHA256;$r.ConfigSHA256=$configs;$r.PreparedQA=$env:GITHUB_RUN_ID
    $r.Stage='arm-dry-run'
    & (Join-Path $PSScriptRoot 'Windows-TexProdArm.ps1') -PreparedRun $env:GITHUB_RUN_ID -RuntimeHash $RuntimeHash -CheckOnly
    $r.Status='prepared';$r.Stage='complete'
 }else{
    if($PreparedQA -cnotmatch '^\d{1,20}$'){throw 'tex-prod-qa-run'}
    $dest=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-prod-qa-'+$PreparedQA)
    Assert-DDDirectoryTree $dest
    $identity=Get-Content -LiteralPath (Get-DDSafePath $dest 'identity.json') -Raw|ConvertFrom-Json
    if($identity.RuntimeSHA256 -cne $RuntimeHash -or $identity.CandidateRun -cne $CandidateRun -or $identity.ProbeSHA256 -cne $ProbeSHA256 -or
       (Get-DDHash (Get-DDSafePath $dest 'DDScenario.dll')) -cne $ProbeSHA256 -or
       $identity.SourceSHA256 -cne (Get-DDHash (Join-Path $PSScriptRoot 'TexProdProbe.cs')) -or
       $identity.OriginalCfgSHA256 -cne $before.Hash -or $identity.OriginalJournalSHA256 -cne $oldJournal -or $identity.OriginalTxnSHA256 -cne $txnHash){throw 'tex-prod-prepared-identity'}
    foreach($mode in @('enabled','disabled')){if((Get-DDHash (Get-DDSafePath $dest ($mode+'.cfg'))) -cne $identity.ConfigSHA256.$mode){throw 'tex-prod-config-pin'}}
    $r.Stage='temporary-upgrade'
    $loader=Expand-DDLoader $work $bep
    $lock=Enter-DDDeploymentLock $root
    try{
        AssertClosed
        if((Get-DDHash $plugin) -cne $old -or (Get-DDHash $journal) -cne $oldJournal -or (Get-DDHash $cfg) -cne $before.Hash -or (Get-DDHash $txn) -cne $txnHash -or (Test-DDOtherExtensions $root)){throw 'tex-prod-race'}
        $backup=Get-DDSafePath $root ('DDOptimizer-0.2-tex-prod-recovery-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($backup)
        [IO.File]::Copy($plugin,(Join-Path $backup 'original.dll'),$false)
        [IO.File]::Copy($journal,(Join-Path $backup 'original.json'),$false)
        Write-DDPresetNew (Join-Path $backup 'original.cfg') $before.Bytes
        if((Get-DDHash (Join-Path $backup 'original.dll')) -cne $old -or (Get-DDHash (Join-Path $backup 'original.json')) -cne $oldJournal -or (Get-DDHash (Join-Path $backup 'original.cfg')) -cne $before.Hash){throw 'tex-prod-backup'}
        $changed=$true;$r.InstallationModified=$true
        Undo-DDInstall $root
        Invoke-DDInstall $root $runtime $loader $RuntimeHash
        if((Read-DDJournal $root).PluginSHA256 -cne $RuntimeHash -or (Get-DDHash $plugin) -cne $RuntimeHash -or (Get-DDLoaderState $root) -cne 'Pinned' -or (Read-DDJournal $root).OwnsLoader -ne $original.OwnsLoader){throw 'tex-prod-upgrade'}
    }finally{$lock.Dispose()}
    $armReceipts=@{}
    foreach($mode in @('enabled','disabled')){
        $r.Stage='arm-'+$mode
        $lock=Enter-DDDeploymentLock $root
        try{
            AssertClosed
            $current=Read-DDPresetBytes $cfg
            if($null -eq $lastConfig){if($current.Hash -cne $before.Hash){throw 'tex-prod-config-race'}}
            elseif(-not(Test-DDPresetRuntimeEquivalent $current.Bytes $lastConfig)){throw 'tex-prod-config-race'}
            $lastConfig=[IO.File]::ReadAllBytes((Get-DDSafePath $dest ($mode+'.cfg')))
            $configChanged=$true
            Set-DDPresetExact $root @{Dir=$backup} $current.Hash $lastConfig $false
        }finally{$lock.Dispose()}
        $r.EditorLaunched=$true
        $lines=@(& (Join-Path $PSScriptRoot 'Windows-TexProdArm.ps1') -PreparedRun $PreparedQA -ProbeSHA256 $ProbeSHA256 -RuntimeHash $RuntimeHash -Mode $mode -Live | ForEach-Object { Write-Host $_; $_ })
        $line=@($lines|Where-Object {$_ -like 'TEX_LIVE_RECEIPT *'})
        if($line.Count -ne 1){throw 'tex-prod-arm-receipt'}
        $armReceipts[$mode]=$line[0].Substring(17)|ConvertFrom-Json
    }
    $e=$armReceipts.enabled.Signals;$d=$armReceipts.disabled.Signals
    $r.MemoryComparable=($e.'manifest-count' -ceq $d.'manifest-count' -and $e.manifest -ceq $d.manifest -and
       $e.'memory-quality' -like 'qualified *' -and $d.'memory-quality' -like 'qualified *' -and
       ($e.'ready-sanity' -split ' ')[-1] -ceq ($d.'ready-sanity' -split ' ')[-1] -and
       ($e.'ready-sanity' -split ' ')[-2] -ceq ($d.'ready-sanity' -split ' ')[-2])
    $r.Status='observed';$r.Stage='complete'
 }
}catch{$r.Reason=if($_.Exception.Message -cmatch '^tex-[a-z0-9-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name};$r.FailureLine=$_.InvocationInfo.ScriptLineNumber}
finally{
 if($changed){
    try{
        AssertClosed
        if(Test-DDOtherExtensions $root){throw 'tex-prod-rollback-extension-conflict'}
        $lock=Enter-DDDeploymentLock $root
        try{
            $journalExists=Test-Path -LiteralPath $journal -PathType Leaf;$pluginExists=Test-Path -LiteralPath $plugin -PathType Leaf
            if($journalExists -ne $pluginExists){throw 'tex-prod-rollback-partial'}
            if($journalExists){
                $j=Read-DDJournal $root;$h=Get-DDHash $plugin
                if($j.PluginSHA256 -cne $h){throw 'tex-prod-rollback-conflict'}
                if($h -ceq $RuntimeHash){Undo-DDInstall $root}elseif($h -cne $old){throw 'tex-prod-rollback-conflict'}
            }
            if(-not(Test-Path -LiteralPath $journal) -and -not(Test-Path -LiteralPath $plugin)){Invoke-DDInstall $root (Join-Path $backup 'original.dll') $loader $old}
            if($configChanged){
                $current=Read-DDPresetBytes $cfg
                if($current.Hash -cne $before.Hash){
                    if($null -eq $lastConfig -or -not(Test-DDPresetRuntimeEquivalent $current.Bytes $lastConfig)){throw 'tex-prod-rollback-config-concurrent'}
                    Set-DDPresetExact $root @{Dir=$backup} $current.Hash $before.Bytes $false
                }
            }
            $restored=Read-DDJournal $root
            if((Get-DDHash $plugin) -cne $old -or $restored.PluginSHA256 -cne $old -or $restored.OwnsLoader -ne $original.OwnsLoader -or (Get-DDLoaderState $root) -cne 'Pinned' -or (Get-DDHash $cfg) -cne $before.Hash -or (Get-DDHash $txn) -cne $txnHash){throw 'tex-prod-rollback-postcheck'}
            $r.Rollback='restored-025-runtime-cfg-preset'
            Assert-DDDirectoryTree $backup
            $items=@(Get-ChildItem -LiteralPath $backup -Force)
            if(@($items|Where-Object {$_.PSIsContainer -or ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $_.Name -cnotin @('original.dll','original.json','original.cfg')}).Count){throw 'tex-prod-backup-conflict'}
            foreach($item in $items){[IO.File]::Delete($item.FullName)};[IO.Directory]::Delete($backup)
        }finally{$lock.Dispose()}
    }catch{$r.Rollback='unverified-backup-retained';$r.Issues+=@('rollback-incomplete')}
 }
 if($work){Remove-Item -LiteralPath $work -Recurse -Force}
 if($r.Status -ceq 'observed' -and $r.Rollback -ceq 'restored-025-runtime-cfg-preset' -and -not $r.Issues.Count){$r.Status='product-functional'}
 elseif($r.Status -ceq 'observed'){$r.Status='incomplete'}
 Write-Output ('TEX_PRODUCT_ACCEPTANCE '+($r|ConvertTo-Json -Depth 6 -Compress))
}
if($r.Status -cnotin @('prepared','product-functional')){throw 'tex-prod-acceptance-incomplete'}
