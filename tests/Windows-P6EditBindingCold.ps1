[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Common.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/Protocol.ps1')
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$i=Find-DDInstallation
Assert-DDEditorClosed $i.Root
if(@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count){throw 'binding-cold-active-editor'}
# Read the exact previously observed control log, not raw user logs.
$r=[ordered]@{Schema=1;Status='unavailable';ExpectedPID=24740;ExpectedSHA256='19C29B6E373E3453E4347091EC341831DDB7F6B5FE255CC2677E0D703899A311';Records=@()}
try{
    $log=Get-DDSafePath $i.Root 'BepInEx/LogOutput.log'
    if((Get-Item -LiteralPath $log).Length -le 1048576 -and (Get-DDHash $log) -ceq $r.ExpectedSHA256){
        $m=@(Read-DDMarkers $log|Where-Object {$_.EditorPid -eq 24740 -and $_.PluginSHA256 -ceq '00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36' -and $_.GameSHA256 -ceq $i.GameHash})
        $r.Records=@(foreach($row in $m){
            @{Utc=$row.Utc.ToString('O');Kind=$row.Kind;CPUCopy=$row.Features.CPUCopy;Decoder=$row.Features.Decoder;Allocation=$row.Features.Allocation;Lazy=$row.Features.Lazy;Layout=$row.Features.Layout;
                ImportsStarted=$row.Features.Imports.Started;ImportsCompleted=$row.Features.Imports.Completed;ImportsFailed=$row.Features.Imports.Failed;ImportsPending=$row.Features.Imports.Pending;FailureKinds=$row.Features.Imports.FailureKinds}
        })
        if($m.Count){$r.Status='exact-control-markers'}
    }
}finally{$r|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $PackageDirectory 'control-import-reasons.json') -Encoding UTF8}
# Only independent cold-load/render/grid on the already preserved archive.
# Do not repeat the confirmed warm failure, drag, edits, or performance tests.
& (Join-Path $PSScriptRoot 'Windows-P6Reference.ps1') -RunDirectory $RunDirectory -PackageDirectory $PackageDirectory -BindingProbe -ColdOnly
