[CmdletBinding()]
param(
    [string]$RunDirectory,
    [string]$PackageDirectory,
    [ValidateSet('Preflight','Control','HBlock')]
    [string]$Mode = 'Preflight'
)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/ReferencePlan.ps1')

if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or
   $env:GITHUB_REF -cne 'refs/heads/cpu/ddoptimizer-0.3.0' -or
   $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not $env:DD_P5_TOKEN){throw 'c6f-run-scope'}

$token=$env:DD_P5_TOKEN
$env:DD_P5_TOKEN=$null
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)

$matrix=[ordered]@{
    Schema=2
    Task='C6-F'
    Revision=$env:GITHUB_SHA
    Mode=$Mode
    Status='incomplete'
    Stage='preflight'
    ProductRebuilt=$false
    PowerShellValidation='parser-and-entrypoint-parameter-check; legacy-helper-StrictMode-incompatible-not-forced'
    PriorColdArms=$(if($Mode -ceq 'HBlock'){2}else{0})
    ColdArms=0
    TotalColdArms=0
    UniqueMasks=@()
    Applicability=[ordered]@{
        L=[ordered]@{Decision='deferred-not-proven';Boundary='AVPro BeginOpenSource low-latency bool on two fixed H264 streams';Evidence='C4 measured -4.72565% relative CPU but focus mismatch and camera FPS -5.1100%';Missing='comparable material effect above drift/KPI';Risk='latency/playback behavior';Cost='low';Effect='steady scene CPU'}
        H=[ordered]@{Decision='admitted';Boundary='Native.SetHapNotchLCEnabled bool on two fixed H264 streams';Evidence='C1.1 effective true; exact H264 streams; exact setter pinned at backend open';Missing='steady-state CPU magnitude';Risk='codec compatibility if scope escapes H264';Cost='low';Effect='steady scene CPU or load'}
        S=[ordered]@{Decision='deferred-not-proven';Boundary='Native.SetStereoDetectEnabled';Evidence='effective true, fallback packing None';Missing='proved 2D/stereo semantics and consumer safety';Risk='stereo interpretation';Cost='low';Effect='load or steady scene CPU'}
        D=[ordered]@{Decision='deferred-not-proven';Boundary='six Unity exact-size RT depth D16';Evidence='depth 16 D16_UNorm on all six';Missing='depth/stencil consumers, alpha/pixel equivalence, CPU attribution';Risk='render/alpha/dual-output correctness';Cost='medium';Effect='RAM/VRAM primarily'}
        U=[ordered]@{Decision='inapplicable-proven';Boundary='presentation copy';Evidence='no demonstrated redundant copy/resolve on observed path';Missing='none for current reference';Risk='pixel continuity';Cost='high';Effect='steady scene CPU/GPU'}
        V=[ordered]@{Decision='deferred-not-proven';Boundary='visibility/presentation work';Evidence='three active cameras and one renderer consumer per player';Missing='multi-camera phase-safe invisibility boundary';Risk='phase/visibility/second-output correctness';Cost='high';Effect='steady scene CPU'}
        R=[ordered]@{Decision='inapplicable-proven';Boundary='decoder sharing';Evidence='eight distinct sources and eight distinct players';Missing='none for current reference';Risk='phase mismatch';Cost='high';Effect='steady scene CPU'}
        C=[ordered]@{Decision='deferred-not-proven';Boundary='CatalogTexturePatch Tick visibility work';Evidence='known periodic managed path';Missing='measured catalog CPU attribution under relevant workload';Risk='catalog lifecycle/drag/eviction';Cost='medium';Effect='catalog CPU'}
        M=[ordered]@{Decision='deferred-not-proven';Boundary='native/media active work';Evidence='lifecycle already closes media on static';Missing='proved unnecessary active native workload';Risk='playback/lifecycle correctness';Cost='medium';Effect='steady scene CPU'}
    }
    Factors=[ordered]@{L='deferred-not-proven';H='admitted';S='deferred-not-proven';D='deferred-not-proven';U='inapplicable-proven';V='deferred-not-proven';R='inapplicable-proven';C='deferred-not-proven';M='deferred-not-proven'}
    PriorControl=[ordered]@{
        Run=48042600539
        ArtifactSHA256='2fe997dfcf952827f25d584174e33a3dbaa71fa2dd1b9a66582aa215f80733d3'
        CPUmsPerSecond=3138.023314770932
        FPS=112.069
        Comparable=$true
    }
    PriorInvalidArm=[ordered]@{
        Run=48043517457
        ArtifactSHA256='734fced948f2aa00bcc4ddbaf6af35f7f33371de4e33a40a4967155ba5f82674'
        Mask='0000'
        Reason='focus-agreement-false'
        CPUmsPerSecond=3538.4950919330136
        FPS=113.944
        Comparable=$false
    }
    Comparison=$null
    OriginalHashes=$null
    AdapterSHA256=$null
    PreflightEvidence=[ordered]@{
        Run=48042326160
        ArtifactSHA256='1b1c41533e289f1520d1a2729d2d3aeb40b8a7fb8b62c04e0344a9fa037e617c'
        AdapterSHA256='5CC840715D3D07C9F90267F279C494A0752D83BEF441BBFCCA2AB9086E3C727C'
    }
    NegativeCleanupCheck=$null
    Arms=@()
    Errors=@()
    Issues=@()
}
$checkpoint=Join-Path $PackageDirectory 'C6-matrix.json'
$i=$null
$paths=$null
$adapter=$null

function Save-C6Matrix {
    $matrix|ConvertTo-Json -Depth 14|Set-Content -LiteralPath $checkpoint -Encoding UTF8
}
function Get-C6SafeText([string]$Text,[string]$Fallback) {
    if(-not $Text){return $Fallback}
    $v=($Text -replace '[\r\n\t]+',' ').Trim()
    if($v.Length -gt 180){$v=$v.Substring(0,180)}
    if($v -match '(?i)https?://|[A-Za-z]:\\|token|authorization|bearer|github_pat|ghp_'){return $Fallback}
    if($v -cnotmatch '^[A-Za-z0-9 ._:+(),-]{1,180}$'){return $Fallback}
    $v
}
function Add-C6Error($Record,[string]$Action) {
    $ex=$Record.Exception
    $chain=@()
    $cur=$ex
    for($n=0;$cur -and $n -lt 3;$n++){
        $chain+=@($cur.GetType().Name)
        $cur=$cur.InnerException
    }
    $target=if($ex.TargetSite){$ex.TargetSite.Name}else{'unknown'}
    $command=if($Record.InvocationInfo -and $Record.InvocationInfo.MyCommand){$Record.InvocationInfo.MyCommand.Name}else{'unknown'}
    $matrix.Errors+=@([ordered]@{
        Stage=$matrix.Stage
        Action=$Action
        Type=$ex.GetType().Name
        Message=(Get-C6SafeText $ex.Message $ex.GetType().Name)
        CallChain=@($chain|Select-Object -First 3)
        Target=(Get-C6SafeText $target 'unknown')
        Command=(Get-C6SafeText $command 'unknown')
    })
    Save-C6Matrix
}
function C6Closed {
    Assert-DDEditorClosed $i.Root
    if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'c6f-editor-active'}
}
function C6Hashes {
    $out=[ordered]@{}
    foreach($key in $paths.Keys){$out[$key]=Get-DDHash $paths[$key]}
    $out
}
function C6Unchanged {
    $now=C6Hashes
    foreach($key in $matrix.OriginalHashes.Keys){
        if($now[$key] -cne $matrix.OriginalHashes[$key]){throw 'c6f-installation-changed'}
    }
    if((Get-DDLoaderState $i.Root) -cne 'Pinned' -or (Test-DDOtherExtensions $i.Root)){throw 'c6f-installation-conflict'}
}
function C6Median($items) {
    $a=@($items|Where-Object {$_ -is [ValueType]}|Sort-Object)
    if(-not $a.Count -or $a.Count -ne @($items).Count){return $null}
    if($a.Count%2){return [double]$a[[int][math]::Floor($a.Count/2)]}
    ([double]$a[($a.Count/2-1)]+[double]$a[($a.Count/2)])/2
}
function Test-C6CleanupFields($r) {
    return ($r.CleanupDeferred -eq $false -and
        $r.Exited -eq $true -and $r.ExitCode -eq 0 -and
        $r.AdapterRemoved -eq $true -and
        $r.RuntimeUnchanged -eq $true -and $r.ConfigUnchanged -eq $true -and
        $r.ReferenceUnchanged -eq $true -and $r.RecoveryAfter -ceq 'clear')
}
function Test-C6ReceiptCleanup($r) {
    if(-not (Test-C6CleanupFields $r)){return $false}
    if($r.LocalScratchId -cnotmatch '^ddoptimizer-ab-[a-f0-9]{32}$'){return $false}
    $scratch=Join-Path ([IO.Path]::GetTempPath()) $r.LocalScratchId
    if(Test-Path -LiteralPath $scratch){return $false}
    if(Test-Path -LiteralPath (Get-DDSafePath $i.Root 'BepInEx/plugins/DDScenario.dll')){return $false}
    return $true
}
function Test-C6NegativeCleanupReceipt {
    # Exact decisive cleanup fields from run 48037804337 / artifact ZIP
    # SHA256 df3315a4ead2798a6645b8ee1424de9bb2e4c4f0472523abbc97f381ff941b66.
    $negative=[pscustomobject]@{
        CleanupDeferred=$true
        Exited=$true
        ExitCode=0
        AdapterRemoved=$true
        RuntimeUnchanged=$true
        ConfigUnchanged=$true
        ReferenceUnchanged=$true
        RecoveryAfter='clear'
    }
    $accepted=Test-C6CleanupFields $negative
    $matrix.NegativeCleanupCheck=[ordered]@{
        Run=48037804337
        ArtifactSHA256='df3315a4ead2798a6645b8ee1424de9bb2e4c4f0472523abbc97f381ff941b66'
        CleanupDeferred=$true
        Accepted=$accepted
        Expected='FAIL'
    }
    if($accepted){throw 'c6f-negative-cleanup-selftest'}
}
function C6Observe([string]$mask,[string]$label) {
    C6Closed
    C6Unchanged
    if($mask -cnotin @('0000','0010')){throw 'c6f-mask-not-admitted'}
    $dest=Join-Path $PackageDirectory $label
    [void][IO.Directory]::CreateDirectory($dest)
    $row=[ordered]@{
        Label=$label;Mask=$mask;Workload='fixed-animated-8';Status='not-run'
        ActualFlags=$null;CPUmsPerSecond=$null;CPUPercent=$null;FPS=$null
        RAMPrivateMiB=$null;WorkingSetMiB=$null;GPUDedicatedMiB=$null;GPUSharedMiB=$null
        Focus=$null;View=$null;Topology=$null;Samples=0;Seconds=$null
        Cleanup=$false;ScratchAbsent=$false;PermitAbsent=$false;AdapterAbsent=$false
        Functional=$false;Comparable=$false;Issues=@();InvocationError=$null
    }
    $matrix.ColdArms++
    $matrix.TotalColdArms=$matrix.PriorColdArms+$matrix.ColdArms
    if($matrix.TotalColdArms -gt 12){throw 'c6f-cold-arm-budget'}
    $matrix.UniqueMasks=@($matrix.UniqueMasks+$mask|Select-Object -Unique)
    if($matrix.UniqueMasks.Count -gt 8){throw 'c6f-mask-budget'}
    Save-C6Matrix
    $invokeError=$null
    $env:DD_P5_TOKEN=$token
    try {
        & (Join-Path $PSScriptRoot 'Windows-P6Reference.ps1') -RunDirectory (Join-Path $RunDirectory $label) -PackageDirectory $dest -PreparedAdapter $adapter -PreparedAdapterSHA256 $matrix.AdapterSHA256 -VideoProbe -C6Mask $mask | Out-Null
    } catch {
        $invokeError=$_
        $row.InvocationError=$_.Exception.GetType().Name
        Add-C6Error $_ ('reference-'+$mask)
    } finally {
        $env:DD_P5_TOKEN=$null
    }

    $rp=Join-Path $dest 'reference-receipt.json'
    if(Test-Path -LiteralPath $rp -PathType Leaf){
        $r=Get-Content -LiteralPath $rp -Raw|ConvertFrom-Json
        $row.Status=$r.Status
        $row.Issues=@($r.Issues)
        $row.ActualFlags=$r.CpuSignals.'c6-native'
        $row.Functional=($r.ForwardingVerified -eq $true -and $r.Status -ceq 'c11-video-observed')
        $scratch=if($r.LocalScratchId -cmatch '^ddoptimizer-ab-[a-f0-9]{32}$'){Join-Path ([IO.Path]::GetTempPath()) $r.LocalScratchId}else{$null}
        $row.ScratchAbsent=($scratch -and -not(Test-Path -LiteralPath $scratch))
        $row.PermitAbsent=($row.ScratchAbsent -or ($scratch -and -not(Test-Path -LiteralPath (Join-Path $scratch 'permit'))))
        $row.AdapterAbsent=-not(Test-Path -LiteralPath (Get-DDSafePath $i.Root 'BepInEx/plugins/DDScenario.dll'))
        $row.Cleanup=(Test-C6ReceiptCleanup $r) -and $row.PermitAbsent

        $w=$r.CpuSignals.'p4-window-c11-a1'
        if($w -cmatch '^1 ([01]) 1 1 1 1 \d+(?:\.\d+)? \d+ \d+(?:\.\d+)? \d+ (\d+) (\d+)$' -and $Matches[2] -eq $Matches[3]){$row.Focus=$Matches[1]}
        $row.View=$r.CpuSignals.'smoke-view-c11-a1'
        $t1=$r.CpuSignals.'c11-a1-topology-before'
        $t2=$r.CpuSignals.'c11-a1-topology-after'
        if($t1 -and $t1 -ceq $t2){
            $row.Topology=(@(($t1 -split "\r?\n") -replace '^camera -?\d+ ','camera ' | Sort-Object) -join '|')
        }
        $fps=$r.CpuSignals.'p4-fps-c11-a1'
        if($fps -cmatch '^\d+(?:\.\d+)?(?: \d+(?:\.\d+)?)*$'){
            $row.FPS=C6Median @($fps.Split(' ')|ForEach-Object {[double]::Parse($_,[Globalization.CultureInfo]::InvariantCulture)})
        }
    }

    $sp=Join-Path $dest 'c11-video-samples.json'
    if(Test-Path -LiteralPath $sp -PathType Leaf){
        $s=Get-Content -LiteralPath $sp -Raw|ConvertFrom-Json
        $samples=@($s.Windows.'c11-a1')
        if($s.Status -ceq 'complete' -and $s.AdapterSHA256 -ceq $matrix.AdapterSHA256 -and $samples.Count -eq 6){
            $sec=($samples|ForEach-Object {$_.CPUAttribution.Seconds}|Measure-Object -Sum).Sum
            $ticks=($samples|ForEach-Object {$_.CPUAttribution.ProcessTicks}|Measure-Object -Sum).Sum
            if($sec -gt 0 -and $s.LogicalProcessors -eq 16){
                $row.CPUmsPerSecond=$ticks/10000/$sec
                $row.CPUPercent=$row.CPUmsPerSecond/160
            }
            $row.Samples=$samples.Count
            $row.Seconds=$sec
            foreach($key in @('RAMPrivateMiB','WorkingSetMiB','GPUDedicatedMiB','GPUSharedMiB')){
                $row[$key]=C6Median @($samples|ForEach-Object {$_.$key})
            }
        }
    }
    $row.Comparable=($row.Functional -and $row.Cleanup -and $row.Samples -eq 6 -and
        $null -ne $row.Focus -and $row.View -and $row.Topology -and
        $null -ne $row.CPUmsPerSecond -and $row.CPUmsPerSecond -gt 0 -and
        $null -ne $row.FPS -and $row.FPS -gt 0)
    $matrix.Arms+=@($row)
    Save-C6Matrix
    C6Closed
    C6Unchanged
    if(-not $row.Cleanup){throw ('c6f-cleanup-invalid-'+$mask)}
    if(-not $row.Comparable){throw ('c6f-arm-invalid-'+$mask)}
    return $row
}

try {
    Test-C6NegativeCleanupReceipt
    $matrix.Stage='discover-installation'
    $i=Find-DDInstallation
    $matrix.Stage='closed-editor'
    C6Closed
    $matrix.Stage='hash-installation'
    $managed=Split-Path -Parent $i.Assembly
    $paths=[ordered]@{
        Runtime=(Get-DDSafePath $i.Root $script:DDPlugin)
        Config=(Get-DDSafePath $i.Root 'BepInEx/config/org.ddoptimizer.core.cfg')
        Journal=(Get-DDSafePath $i.Root $script:DDJournal)
        Game=$i.Assembly
        AVPro=(Join-Path $managed 'AVProVideo.Runtime.dll')
        Native=(Join-Path (Split-Path -Parent $managed) 'Plugins/x86_64/AVProVideo.dll')
    }
    $matrix.OriginalHashes=C6Hashes
    if($i.BuildId -ne '26266074' -or
       $matrix.OriginalHashes.Runtime -cne '00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36' -or
       $matrix.OriginalHashes.Game -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or
       $matrix.OriginalHashes.AVPro -cne '54BE3F29182EBA34D30D945D71CD39F32AC4233A725F2F2174A1E9F9E1452D23' -or
       $matrix.OriginalHashes.Native -cne '9F030822D810FB2C771FE5935A5494F310C32789ECA8C55DB80B51B611CF5464'){
        throw 'c6f-pinned-identity'
    }
    $matrix.Stage='verify-installation'
    C6Unchanged
    $matrix.Stage='reference-plan'
    $reference=Read-DDReferencePlan (Split-Path -Parent $PSScriptRoot) $i
    if($reference.ManifestSHA256 -cne 'F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63' -or
       (Get-DDHash (Get-DDReferenceFile (Join-Path $reference.Root 'reference-story') 'reference.ddstory')) -cne '50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702'){
        throw 'c6f-reference-identity'
    }
    Save-C6Matrix

    $adapter=Join-Path $RunDirectory 'DDScenario.dll'
    $matrix.Stage='compile-adapter'
    & (Join-Path $PSScriptRoot '../scripts/Build.ps1') -GameRoot $i.Root -ScenarioOnly -ScenarioOutput $adapter -C6Scenario
    $matrix.AdapterSHA256=Get-DDHash $adapter
    if($matrix.AdapterSHA256 -cnotmatch '^[A-F0-9]{64}$'){throw 'c6f-adapter-hash'}
    if($Mode -cne 'Preflight' -and $matrix.AdapterSHA256 -cne $matrix.PreflightEvidence.AdapterSHA256){throw 'c6f-adapter-preflight-mismatch'}
    $matrix.Stage='post-compile'
    C6Unchanged

    if($Mode -ceq 'Preflight'){
        $matrix.Status='preflight-passed'
        $matrix.Stage='complete'
        Save-C6Matrix
        return
    }

    if($Mode -ceq 'Control'){
        $matrix.Stage='control'
        $row=C6Observe '0000' 'control-0000'
        $matrix.Status='control-valid'
        $matrix.Stage='complete'
        Save-C6Matrix
        return
    }

    $matrix.Stage='h-block'
    $a=C6Observe '0000' 'h-control-start'
    $h=C6Observe '0010' 'h-single'
    $b=C6Observe '0000' 'h-control-end'
    $same=($a.Focus -ceq $h.Focus -and $a.Focus -ceq $b.Focus -and
        $a.View -ceq $h.View -and $a.View -ceq $b.View -and
        $a.Topology -ceq $h.Topology -and $a.Topology -ceq $b.Topology)
    $base=($a.CPUmsPerSecond+$b.CPUmsPerSecond)/2.0
    $fpsBase=($a.FPS+$b.FPS)/2.0
    $drift=[math]::Abs($b.CPUmsPerSecond-$a.CPUmsPerSecond)/$base*100.0
    $delta=($h.CPUmsPerSecond-$base)/$base*100.0
    $fpsRatio=$h.FPS/$fpsBase
    $memory=[ordered]@{}
    $memoryOk=$true
    foreach($key in @('RAMPrivateMiB','WorkingSetMiB','GPUDedicatedMiB','GPUSharedMiB')){
        $control=([double]$a[$key]+[double]$b[$key])/2.0
        $ratio=if($control -gt 0){[double]$h[$key]/$control}else{1.0}
        $memory[$key]=[ordered]@{Control=$control;Candidate=[double]$h[$key];Ratio=$ratio}
        if($ratio -gt 1.05){$memoryOk=$false}
    }
    $decision=if(-not $same){'inconclusive-context-mismatch'}elseif($drift -gt 10){'inconclusive-control-drift'}elseif($delta -le -15 -and [math]::Abs($delta) -gt $drift -and $fpsRatio -ge 0.97 -and $memoryOk){'screen-promising'}else{'screen-no-material-win'}
    $matrix.Comparison=[ordered]@{
        Factor='H';Mask='0010';ControlCPUmsPerSecond=$base;CandidateCPUmsPerSecond=$h.CPUmsPerSecond
        CPUPercentPointDelta=(($h.CPUmsPerSecond-$base)/160.0);CPURelativeDeltaPercent=$delta
        ControlDriftPercent=$drift;ControlFPS=$fpsBase;CandidateFPS=$h.FPS;FPSRatio=$fpsRatio
        Memory=$memory;MemoryGate=$memoryOk;FocusViewTopologyMatched=$same
        FrameIntervalP95='not-tested';Decision=$decision
    }
    $matrix.Status=$decision
    $matrix.Stage='complete'
    Save-C6Matrix
} catch {
    Add-C6Error $_ $matrix.Stage
    if($matrix.Status -cne 'control-valid'){$matrix.Status='incomplete'}
    $matrix.Issues+=@(Get-C6SafeText $_.Exception.Message $_.Exception.GetType().Name)
    Save-C6Matrix
    throw
} finally {
    $env:DD_P5_TOKEN=$null
    $token=$null
    Save-C6Matrix
}
