[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/ReferencePlan.ps1')
if($env:GITHUB_REPOSITORY -cne 'Sir-Modak/DDOptimizer' -or $env:GITHUB_REF -cne 'refs/heads/cpu/ddoptimizer-0.3.0' -or $env:GITHUB_RUN_ATTEMPT -ne '1' -or -not $env:DD_P5_TOKEN){throw 'c6-run-scope'}
$token=$env:DD_P5_TOKEN;$env:DD_P5_TOKEN=$null
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$matrix=[ordered]@{Schema=1;Revision=$env:GITHUB_SHA;Status='incomplete';Stage='preflight';MaskOrder='LSHD';Seed=20261208;ProductRebuilt=$false;Factors=[ordered]@{
L='eligible-C3-bridge-interaction-only';H='conditional-exact-H264-native-setter';S='not-admitted-actual-2D-packing-and-consumers-unverified';
D='not-admitted-depth-stencil-indirect-consumers-and-pixel-equivalence-unverified';U='not-applicable-no-demonstrated-extra-copy-exact-size-RT';
V='not-admitted-no-equivalent-invisible-consumer-boundary';R='not-applicable-eight-distinct-sources-no-safe-equivalent-sharing';
C='not-admitted-no-attributed-redundant-catalog-cost';M='not-admitted-no-proven-unused-native-work'
};OriginalHashes=$null;AdapterSHA256=$null;Queue=@();Arms=@();Unmeasured=@();Confirmation=@();Issues=@()}
$checkpoint=Join-Path $PackageDirectory 'C6-matrix.json'
function Save-C6Matrix { $matrix|ConvertTo-Json -Depth 14|Set-Content -LiteralPath $checkpoint -Encoding UTF8 }
function C6Closed { Assert-DDEditorClosed $i.Root; if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'c6-editor-active'} }
function C6Hashes {
    $out=[ordered]@{}
    foreach($key in $paths.Keys){$out[$key]=Get-DDHash $paths[$key]}
    $out
}
function C6Unchanged {
    $now=C6Hashes
    foreach($key in $matrix.OriginalHashes.Keys){if($now[$key] -cne $matrix.OriginalHashes[$key]){throw 'c6-installation-changed'}}
    if((Get-DDLoaderState $i.Root) -ne 'Pinned' -or (Test-DDOtherExtensions $i.Root)){throw 'c6-installation-conflict'}
}
function C6Median($items) {
    $a=@($items|Where-Object {$_ -is [ValueType]}|Sort-Object)
    if(-not $a.Count -or $a.Count -ne @($items).Count){return $null}
    if($a.Count%2){return [double]$a[[int][math]::Floor($a.Count/2)]}
    return ([double]$a[($a.Count/2-1)]+[double]$a[($a.Count/2)])/2
}
function C6Observe([string]$mask,[string]$label,[bool]$confirm) {
    C6Closed;C6Unchanged
    $dest=Join-Path $PackageDirectory $label
    [void][IO.Directory]::CreateDirectory($dest)
    $row=[ordered]@{Label=$label;Mask=$mask;Workload='fixed-animated-8';Confirm=$confirm;Status='not-run';ActualFlags=$null;CPUmsPerSecond=$null;CPUPercent=$null;FPS=$null;RAMPrivateMiB=$null;WorkingSetMiB=$null;GPUDedicatedMiB=$null;GPUSharedMiB=$null;Focus=$null;View=$null;Topology=$null;Quality='not-tested';FrameIntervalP95='not-tested';RelativeDelta=$null;DeltaPP=$null;Cleanup=$false;Functional=$false;Comparable=$false}
    $env:DD_P5_TOKEN=$token
    try{& (Join-Path $PSScriptRoot 'Windows-P6Reference.ps1') -RunDirectory (Join-Path $RunDirectory $label) -PackageDirectory $dest -PreparedAdapter $adapter -PreparedAdapterSHA256 $matrix.AdapterSHA256 -VideoProbe -C6Mask $mask -C6Confirm:$confirm|Out-Null}catch{}
    finally{$env:DD_P5_TOKEN=$null}
    $rp=Join-Path $dest 'reference-receipt.json'
    if(Test-Path -LiteralPath $rp -PathType Leaf){
        $r=Get-Content -LiteralPath $rp -Raw|ConvertFrom-Json
        $row.Status=$r.Status;$row.Issues=@($r.Issues);$row.ActualFlags=$r.CpuSignals.'c6-native'
        $row.Functional=$r.ForwardingVerified -eq $true -and $r.Status -ceq 'c11-video-observed'
        $row.Quality=if($row.Functional){'native-playback-view-gates-passed-pixel-and-frame-drops-not-tested'}else{'not-confirmed'}
        $row.Cleanup=$r.Exited -and $r.ExitCode -eq 0 -and $r.AdapterRemoved -and $r.RuntimeUnchanged -and $r.ConfigUnchanged -and $r.ReferenceUnchanged -and $r.RecoveryAfter -ceq 'clear'
        $w=$r.CpuSignals.'p4-window-c11-a1'
        if($w -cmatch '^1 ([01]) 1 1 1 1 \d+(?:\.\d+)? \d+ \d+(?:\.\d+)? \d+ (\d+) (\d+)$' -and $Matches[2] -eq $Matches[3]){$row.Focus=$Matches[1]}
        $row.View=$r.CpuSignals.'smoke-view-c11-a1'
        $t1=$r.CpuSignals.'c11-a1-topology-before';$t2=$r.CpuSignals.'c11-a1-topology-after'
        if($t1 -and $t1 -ceq $t2){$row.Topology=(@(($t1 -split "\r?\n") -replace '^camera -?\d+ ','camera ' | Sort-Object) -join '|')}
        $fps=$r.CpuSignals.'p4-fps-c11-a1'
        if($fps -cmatch '^\d+(?:\.\d+)?(?: \d+(?:\.\d+)?)*$'){$row.FPS=C6Median @($fps.Split(' ')|ForEach-Object {[double]::Parse($_,[Globalization.CultureInfo]::InvariantCulture)})}
    }
    $sp=Join-Path $dest 'c11-video-samples.json'
    if(Test-Path -LiteralPath $sp -PathType Leaf){
        $s=Get-Content -LiteralPath $sp -Raw|ConvertFrom-Json
        $samples=@($s.Windows.'c11-a1')
        if($s.Status -ceq 'complete' -and $s.AdapterSHA256 -ceq $matrix.AdapterSHA256 -and $samples.Count -eq $(if($confirm){12}else{6})){
            $sec=($samples|ForEach-Object {$_.CPUAttribution.Seconds}|Measure-Object -Sum).Sum
            $ticks=($samples|ForEach-Object {$_.CPUAttribution.ProcessTicks}|Measure-Object -Sum).Sum
            if($sec -gt 0 -and $s.LogicalProcessors -gt 0){$row.CPUmsPerSecond=$ticks/10000/$sec;$row.CPUPercent=$row.CPUmsPerSecond/10/$s.LogicalProcessors}
            $row.Samples=$samples.Count;$row.Seconds=$sec
            foreach($key in @('RAMPrivateMiB','WorkingSetMiB','GPUDedicatedMiB','GPUSharedMiB')){$row[$key]=C6Median @($samples|ForEach-Object {$_.$key})}
            $row.CPUMin=($samples.CPUPercent|Measure-Object -Minimum).Minimum;$row.CPUMax=($samples.CPUPercent|Measure-Object -Maximum).Maximum
        }
    }
    $row.Comparable=$row.Functional -and $row.Cleanup -and $null -ne $row.Focus -and $row.View -and $row.Topology -and $row.CPUmsPerSecond -gt 0 -and $row.FPS -gt 0
    $matrix.Arms+=@($row);Save-C6Matrix
    if(-not $row.Cleanup){throw 'c6-ownership-or-cleanup-unverified'}
    C6Closed;C6Unchanged
    return $row
}
function C6Match($a,$b) { return $a.Comparable -and $b.Comparable -and $a.Focus -ceq $b.Focus -and $a.View -ceq $b.View -and $a.Topology -ceq $b.Topology }
function C6Compare($row,$baselines) {
    $matched=@($baselines|Where-Object {C6Match $row $_})
    if($matched.Count -lt 2){$row.Comparison='insufficient-matched-controls';return}
    $cpu=($matched.CPUmsPerSecond|Measure-Object -Average).Average
    $pp=($matched.CPUPercent|Measure-Object -Average).Average
    $row.RelativeDelta=100*($row.CPUmsPerSecond/$cpu-1);$row.DeltaPP=$row.CPUPercent-$pp
    $row.ControlDrift=100*(($matched.CPUmsPerSecond|Measure-Object -Maximum).Maximum-($matched.CPUmsPerSecond|Measure-Object -Minimum).Minimum)/$cpu
    $row.FPSRatio=$row.FPS/(($matched.FPS|Measure-Object -Average).Average)
    $row.MemoryGate=$true
    foreach($key in @('RAMPrivateMiB','WorkingSetMiB','GPUDedicatedMiB','GPUSharedMiB')){
        if($null -eq $row[$key] -or @($matched|Where-Object {$null -eq $_[$key]}).Count){$row.MemoryGate=$false;continue}
        $value=($matched|ForEach-Object {$_[$key]}|Measure-Object -Average).Average
        if($row[$key] -gt 1.05*$value){$row.MemoryGate=$false}
    }
    $row.Comparison='matched-screening-not-causal-proof'
    $row.Promising=($row.RelativeDelta -le -15 -and -$row.RelativeDelta -gt $row.ControlDrift -and $row.FPSRatio -ge .97 -and $row.MemoryGate)
}
try{
    $matrix.Stage='discover-installation';$i=Find-DDInstallation
    $matrix.Stage='closed-editor';C6Closed
    $matrix.Stage='hash-installation'
    $managed=Split-Path -Parent $i.Assembly
    $paths=[ordered]@{Runtime=(Get-DDSafePath $i.Root $script:DDPlugin);Config=(Get-DDSafePath $i.Root 'BepInEx/config/org.ddoptimizer.core.cfg');Journal=(Get-DDSafePath $i.Root $script:DDJournal);Game=$i.Assembly;AVPro=(Join-Path $managed 'AVProVideo.Runtime.dll');Native=(Join-Path (Split-Path -Parent $managed) 'Plugins/x86_64/AVProVideo.dll')}
    $matrix.OriginalHashes=C6Hashes
    if($i.BuildId -ne '26266074' -or $matrix.OriginalHashes.Runtime -cne '00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36' -or
       $matrix.OriginalHashes.Game -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or
       $matrix.OriginalHashes.AVPro -cne '54BE3F29182EBA34D30D945D71CD39F32AC4233A725F2F2174A1E9F9E1452D23' -or
       $matrix.OriginalHashes.Native -cne '9F030822D810FB2C771FE5935A5494F310C32789ECA8C55DB80B51B611CF5464'){throw 'c6-pinned-identity'}
    $matrix.Stage='verify-installation';C6Unchanged
    $matrix.Stage='reference-plan';$reference=Read-DDReferencePlan (Split-Path -Parent $PSScriptRoot) $i
    if($reference.ManifestSHA256 -cne 'F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63' -or
       (Get-DDHash (Get-DDReferenceFile (Join-Path $reference.Root 'reference-story') 'reference.ddstory')) -cne '50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702'){throw 'c6-reference-identity'}
    $rand=[Random]::new(20261208)
    $middle=@('1000','0010','1010')
    if($rand.Next(2) -eq 1){$middle=@('0010','1000','1010')}
    $matrix.Queue=@('0000')+$middle+@('0000')
    $matrix.Unmeasured=@(0..15|ForEach-Object {[Convert]::ToString($_,2).PadLeft(4,'0')}|Where-Object {$_[1] -eq '1' -or $_[3] -eq '1'}|ForEach-Object {@{Mask=$_;Reason='S-or-D-not-admitted'}})
    Save-C6Matrix
    $adapter=Join-Path $RunDirectory 'DDScenario.dll'
    $matrix.Stage='compile-adapter'
    & (Join-Path $PSScriptRoot '../scripts/Build.ps1') -GameRoot $i.Root -ScenarioOnly -ScenarioOutput $adapter -C6Scenario
    $matrix.AdapterSHA256=Get-DDHash $adapter
    $matrix.Status='screening';$matrix.Stage='screening';Save-C6Matrix
    $blocked=@();$idx=0
    foreach($mask in $matrix.Queue){
        $idx++
        if(($mask[0] -eq '1' -and $blocked -contains 'L') -or ($mask[2] -eq '1' -and $blocked -contains 'H')){
            $matrix.Unmeasured+=@(@{Mask=$mask;Reason='dependency-functional-gate-failed'});Save-C6Matrix;continue
        }
        $row=C6Observe $mask ('screen-'+$idx+'-'+$mask) $false
        if(-not $row.Functional){
            if($mask -eq '0000'){throw 'c6-control-functional-incomplete'}
            if($mask -eq '1000'){$blocked+=@('L')}
            if($mask -eq '0010'){$blocked+=@('H')}
        }
    }
    $controls=@($matrix.Arms|Where-Object {$_.Mask -eq '0000'})
    foreach($row in @($matrix.Arms|Where-Object {$_.Mask -ne '0000'})){C6Compare $row $controls}
    $matrix.Status='screening-complete';Save-C6Matrix
    $winner=@($matrix.Arms|Where-Object {$_.Promising}|Sort-Object RelativeDelta|Select-Object -First 1)
    if($winner.Count){
        $mask=$winner[0].Mask;$matrix.Confirmation=@('0000',$mask,$mask,'0000');Save-C6Matrix
        $j=0
        foreach($m in $matrix.Confirmation){
            $j++;$row=C6Observe $m ('confirm-'+$j+'-'+$m) $true
            if(-not $row.Functional){throw 'c6-confirm-functional-incomplete'}
        }
        $cc=@($matrix.Arms|Where-Object {$_.Confirm -and $_.Mask -eq '0000'})
        $tt=@($matrix.Arms|Where-Object {$_.Confirm -and $_.Mask -eq $mask})
        foreach($row in $tt){C6Compare $row $cc}
        if(@($tt|Where-Object {$_.Promising}).Count -eq 2){$matrix.Status='promising-CPU-pairs-quality-limits-remain'}else{$matrix.Status='confirmation-inconclusive'}
    }else{$matrix.Status='no-confirmed-screen-winner'}
    C6Unchanged;$matrix.Restored='no-swap-byte-exact'
}catch{
    $msg=$_.Exception.Message
    $matrix.Issues+=@(if($msg -ceq 'Close Dynamic Dungeons Editor at the selected installation before changing it.'){'c6-editor-active'}elseif($msg -ceq 'Empty installation path component.'){'c6-empty-path'}elseif($msg -ceq 'Unsupported Steam build or Assembly-CSharp hash.'){'c6-unsupported-installation'}elseif($msg -cmatch '^c6-[a-z-]+$'){$msg}elseif($msg -cmatch '^Compilation failed\. Compiler diagnostics: (?:CS\d{4}(?:, )?)*$'){$msg}else{$_.Exception.GetType().Name})
    if($matrix.Status -notin @('screening-complete','confirmation-inconclusive')){$matrix.Status='incomplete'}
    throw 'c6-batch-incomplete'
}finally{
    $env:DD_P5_TOKEN=$null;$token=$null;Save-C6Matrix
}
