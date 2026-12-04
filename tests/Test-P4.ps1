[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../tools/benchmark/Protocol.ps1')
function Assert-P4($v,[string]$msg) { if (-not $v) { throw $msg } }
$at=[datetime]::Parse('2026-12-05T00:00:00Z').ToUniversalTime()
function New-P4Arm([string]$phase,[datetime]$base) {
    $feature=if($phase -eq 'B'){'active'}else{'disabled'}
    $game='A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A'
    $plugin='C3DF8F3B0C2EFA65D7F8C91FDD75717D661AE5F223BC122E775B056275B87206'
    $features=[pscustomobject]@{CPUCopy=$feature;Decoder=$feature;Allocation=$feature;Lazy=$feature;Layout=$feature;Pending=0;Waiting=0;Started=1;Completed=1;Evicted=1;Imports=[pscustomobject]@{Started=1;Completed=1;Failed=0;Pending=0;NonMedia=0}}
    $markers=@(for($i=0;$i -le 55;$i++){[pscustomobject]@{Kind=if($i -eq 0){'start'}else{'sample'};Utc=$base.AddSeconds(5*$i);EditorPid=123;GameSHA256=$game;PluginSHA256=$plugin;VSync=1;TargetFPS=-1;Patch=$feature;CapApplied=$false;Released=1;DecodersReleased=1;Features=$features}})
    $steps=[ordered]@{}
    $signals=[ordered]@{'catalog-manifest'=('A'*64)+' 845 675 124';'smoke-manifest'=('A'*64)+' 845 675 124';'catalog-viewport'=('B'*64)+' 3';display='1920 1080 1';settings='1 -1 0';'focus-gate'='1 0';'catalog-focus'='1 0'}
    $arm=[pscustomobject]@{Phase=$phase;PerformanceVersion=1;ValidationStatus='valid';GameSHA256=$game;PluginSHA256=$plugin;ScenarioSHA256='C'*64;ReferenceSHA256='50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702';ReferenceWorkloadSHA256='F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63';Control='same-loader-and-harness';LogicalProcessors=8;Profile='Thumbnail';SteamBuildId='26266074';Loader='Pinned';ProcessStartUtc=$base.ToString('O');EndUtc=$base.AddSeconds(260).ToString('O');EditorPid=123;VSync=1;TargetFPS=-1;Workload=[pscustomobject]@{DisplayGeometry='1920 1080 1'};Markers=$markers;StepEvidence=$steps;StartupSeconds=10;StartupSamples=@();FullSamples=@(1)}
    $n=0
    foreach($name in @('catalog','static','animated','recovery')){
        $start=$base.AddSeconds(5+65*$n);$n++
        $key=if($name -eq 'catalog'){'catalog-start'}else{$name+'-ready'}
        $steps[$key]=$start.ToString('O');$steps[$name+'-end']=$start.AddSeconds(60).ToString('O')
        $collection=@{catalog='CatalogSamples';static='StaticSamples';animated='AnimatedSamples';recovery='RecoverySamples'}[$name]
        $samples=@(1..12|ForEach-Object{[pscustomobject]@{Utc=$start.AddSeconds($_*5).ToString('O');IntervalSeconds=5;RAMPrivateMiB=if($phase -eq 'B'){800}else{1000};WorkingSetMiB=700;CPUPercent=10;GPUValid=$false;GPUSource='unavailable';GPUDedicatedMiB='unavailable';GPUSharedMiB='unavailable'}})
        $arm|Add-Member -NotePropertyName $collection -NotePropertyValue $samples
        $counts=if($name -eq 'animated'){'11 8'}else{'3 0'}
        $signals['p4-window-'+$name]='1 0 1 1 1 1 60.000 3600 0.020 60 1 1'
        $signals['p4-fps-'+$name]=(@('60.000')*60)-join ' '
        $signals['smoke-view-'+$name]='1 '+('D'*64)+' '+$counts+' 1920 1080 1 1 -1'
        $signals['smoke-render-'+$name]='1 0'
    }
    $e=[pscustomobject]@{Status='valid';Signals=$signals;Features=$features;ImportOutcomes=@([pscustomobject]@{Identity='E'*64;Outcome='completed'})}
    [pscustomobject]@{Arm=$arm;Evidence=$e}
}
$a=New-P4Arm A1 $at
$b=New-P4Arm B $at.AddMinutes(10)
$pair=Compare-DDP4 @($a.Arm,$b.Arm) @{A1=$a.Evidence;B=$b.Evidence} $true
Assert-P4 ($pair.ValidWindows -eq 4) ('P4 complete fixture rejected: '+($pair.GlobalIssues -join ',')+' / '+($pair.Windows.static.Issues -join ','))
Assert-P4 ($pair.Windows.static.Metrics.RAMPrivateMiB.Delta.Median.BMinusA1 -eq -200) 'P4 RAM delta invalid.'
Assert-P4 ($pair.Windows.static.Metrics.GPUDedicatedMiB.Delta.Median -eq 'unavailable') 'P4 GPU unavailable became a delta.'
$b.Evidence.Signals['p4-window-animated']='1 1 1 1 1 1 60.000 3600 0.020 60 1 1'
$pair=Compare-DDP4 @($a.Arm,$b.Arm) @{A1=$a.Evidence;B=$b.Evidence} $true
Assert-P4 ($pair.Status -eq 'invalid' -and $pair.ValidWindows -eq 3 -and $pair.Windows.animated.Metrics.RAMPrivateMiB.Delta.Median -eq 'unavailable') 'P4 focus mismatch leaked delta or rejected valid windows.'
$b.Evidence.Signals['p4-window-animated']='1 0 1 0 0 1 60.000 3600 0.020 60 1 1'
$pair=Compare-DDP4 @($a.Arm,$b.Arm) @{A1=$a.Evidence;B=$b.Evidence} $true
Assert-P4 ($pair.ValidWindows -eq 3 -and $pair.Windows.animated.Status -eq 'not-comparable') 'P4 render playback evidence not enforced.'
$b.Arm.StaticSamples=@($b.Arm.StaticSamples|Select-Object -First 11)
$pair=Compare-DDP4 @($a.Arm,$b.Arm) @{A1=$a.Evidence;B=$b.Evidence} $true
Assert-P4 ($pair.ValidWindows -eq 2) 'P4 incomplete window accepted.'
$pair=Compare-DDP4 @($a.Arm,$b.Arm) @{A1=$a.Evidence;B=$b.Evidence} $false
Assert-P4 ($pair.ValidWindows -eq 0) 'P4 unverified rollback accepted.'
foreach($rel in @('scripts/Measure.ps1','scripts/Windows-QA.ps1','tools/benchmark/Benchmark.ps1','tools/benchmark/Compare.ps1','tools/benchmark/Protocol.ps1')){
    $tokens=$null;$errors=$null
    [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot ('../'+$rel)),[ref]$tokens,[ref]$errors)
    Assert-P4 ($errors.Count -eq 0) ('P4 parse error '+$rel)
}
Write-Output 'PASS P4 paired windows, focus/render/playback, contiguous sampling, unavailable GPU and rollback fixtures.'
