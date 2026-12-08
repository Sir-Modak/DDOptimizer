[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/ReferencePlan.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/CpuAttribution.ps1')
$env:DD_P5_TOKEN=$null
[void][IO.Directory]::CreateDirectory($RunDirectory)
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$r=[ordered]@{Schema=1;Status='failed';Revision=$env:GITHUB_SHA;Stage='identity';EditorLaunched=$false;InstallationModified=$false;RuntimeRebuilt=$false}
try{
    Assert-DDWindows
    $i=Find-DDInstallation
    $r.GameSHA256=$i.GameHash;$r.Build=$i.BuildId
    $r.RuntimeSHA256=Get-DDHash (Get-DDSafePath $i.Root $script:DDPlugin)
    if($r.RuntimeSHA256 -cne '00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36' -or
       (Read-DDJournal $i.Root).PluginSHA256 -cne $r.RuntimeSHA256 -or $i.BuildId -ne '26266074' -or
       $i.GameHash -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or (Get-DDLoaderState $i.Root) -ne 'Pinned'){throw 'c1-installation-identity'}
    $reference=Read-DDReferencePlan (Split-Path -Parent $PSScriptRoot) $i
    $r.WorkloadSHA256=$reference.ManifestSHA256;$r.Assets=$reference.Lines.Count
    $r.ReferenceSHA256=Get-DDHash (Get-DDReferenceFile (Join-Path $reference.Root 'reference-story') 'reference.ddstory')
    if($r.WorkloadSHA256 -cne 'F0B0A8313DFD01DC29616C842C62F9175E4BC91470334CC28DA6A878A30DEE63' -or $r.Assets -ne 13 -or $r.ReferenceSHA256 -cne '50EDB829929720E67F6016151EBFCDC47F995BC6B7BE0F94645C75161369B702'){throw 'c1-reference-identity'}
    $cfg=Get-DDSafePath $i.Root 'BepInEx/config/org.ddoptimizer.core.cfg'
    $section='';$values=@{}
    foreach($line in [IO.File]::ReadLines($cfg)){
        if($line -cmatch '^\s*\[([A-Za-z]+)\]\s*$'){$section=$Matches[1];continue}
        if($line -cmatch '^\s*([A-Za-z0-9]+)\s*=\s*(true|false|-?\d{1,8})\s*$'){$values[$section+'/'+$Matches[1]]=$Matches[2]}
    }
    $expected=@{'General/Enabled'='true';'SessionMonitor/Enabled'='true';'Diagnostics/Enabled'='false';'Performance/MaxFPS'='0';'Performance/OverrideVSync'='false';'Thumbnails/ExperimentalReleaseCpuCopy'='true';'Thumbnails/ExperimentalReleasePooledDecoder'='true';'Thumbnails/ExperimentalDirectAllocation'='true';'Thumbnails/MinimumEdgeToReleaseCpuCopy'='512';'Catalog/ExperimentalDeferredLayout'='true';'Catalog/ExperimentalLazyVideoThumbnails'='true'}
    $r.Preset=[ordered]@{}
    foreach($key in $expected.Keys){$r.Preset[$key]=$values[$key];if($values[$key] -ne $expected[$key]){throw 'c1-preset-conflict'}}
    $r.EditorCount=@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count
    $r.Stage='api-self-test'
    Initialize-DDCpuAttribution
    $self=[Diagnostics.Process]::GetCurrentProcess()
    try{
        $a=[DDCpuAttribution]::Read($self)
        $sw=[Diagnostics.Stopwatch]::StartNew();while($sw.ElapsedMilliseconds -lt 80){}
        $b=[DDCpuAttribution]::Read($self)
        $d=Get-DDCpuDelta $a $b
        $r.ThreadTimes=@{Status=$d.Status;ProcessTicks=$d.ProcessTicks;AccountedTicks=$d.AccountedTicks;ResidualTicks=$d.ResidualTicks;BeforeThreads=$a.Threads.Count;AfterThreads=$b.Threads.Count;Failed=$b.Failed;SampleMs=$b.ElapsedMs}
        if($d.Status -ne 'available' -or $d.ProcessTicks -le 0 -or $d.AccountedTicks -le 0){throw 'c1-thread-self-test'}
    }finally{$self.Dispose()}
    try{$r.GpuEngineClass=[bool](Get-CimClass -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction Stop)}catch{$r.GpuEngineClass=$false}
    $r.WPRPresent=[bool](Get-Command wpr.exe -ErrorAction SilentlyContinue)
    $r.WPAPresent=[bool](Get-Command wpa.exe -ErrorAction SilentlyContinue)
    $r.ETW='not-started-no-authorized-system-trace'
    $r.Stage='native-binding-metadata'
    [void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Get-DDSafePath $i.Root 'BepInEx/core/Mono.Cecil.dll')))
    $managed=Split-Path -Parent $i.Assembly
    $av=Join-Path $managed 'AVProVideo.Runtime.dll'
    $r.AVProSHA256=Get-DDHash $av
    if($r.AVProSHA256 -cne '54BE3F29182EBA34D30D945D71CD39F32AC4233A725F2F2174A1E9F9E1452D23'){throw 'c1-avpro-identity'}
    $r.NativeBindings=@()
    foreach($file in @((Join-Path $managed 'UnityEngine.CoreModule.dll'),(Join-Path $managed 'UnityEngine.VideoModule.dll'),$av,$i.Assembly)){
        $assembly=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($file)
        try{
            foreach($t in $assembly.MainModule.GetTypes()){
                if($t.FullName -match 'Unity\.Profiling\.(?:ProfilerRecorder|LowLevel\.Unsafe\.ProfilerRecorderHandle)$|UnityEngine\.Video\.VideoPlayer$|RenderHeads\.Media\.AVProVideo\.(?:MediaPlayer|WindowsMediaPlayer)(?:/.*Windows.*)?$|DynamicDungeons\.Props\.PropVideo(?:Unity)?$'){
                    $methods=@($t.Methods|Where-Object {$_.Name -match '^(?:get_|set_|Update|LateUpdate|FixedUpdate|BeginOpenMedia|OpenMedia|GetAvailable|GetDescription|ToArray|Stop|Start|Dispose|\.ctor)' -and $_.Name -match 'Available|Description|ToArray|Valid|UnitType|WrappedAround|Options|Hardware|VideoApi|Texture|Update|Frame|OpenMedia|Info|Control|\.ctor|Stop|Start|Dispose'})
                    $r.NativeBindings+=@(@{Type=$t.FullName;Fields=@($t.Fields|Where-Object Name -match 'options|hardware|videoApi|videoPlayer|renderTexture'|ForEach-Object FullName);Methods=@($methods|Select-Object -First 80|ForEach-Object FullName)})
                }
            }
        }finally{$assembly.Dispose()}
    }
    $r.Stage='parse-compile-qa-only'
    foreach($file in @('tools/benchmark/Benchmark.ps1','tools/benchmark/CpuAttribution.ps1','tests/Windows-P6Reference.ps1','tests/Windows-C1Prepare.ps1','tests/Windows-C1Profile.ps1')){
        $tokens=$null;$errors=$null
        [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path (Split-Path -Parent $PSScriptRoot) $file),[ref]$tokens,[ref]$errors)
        if($errors.Count){$r.ParseErrors=@($errors|ForEach-Object ErrorId);throw 'c1-parse'}
    }
    $adapter=Join-Path $PackageDirectory 'DDScenario.dll'
    & (Join-Path $PSScriptRoot '../scripts/Build.ps1') -GameRoot $i.Root -ScenarioOnly -ScenarioOutput $adapter
    $r.AdapterSHA256=Get-DDHash $adapter
    $r.Status='prepared-no-launch'
}catch{
    $msg=$_.Exception.Message
    $r.Reason=if($msg -cmatch '^c1-[a-z-]+$'){$msg}elseif($msg -cmatch '^Compilation failed\. Compiler diagnostics: (?:CS\d{4}(?:, )?)*$'){$msg}else{$_.Exception.GetType().Name}
    throw 'c1-preparation-failed'
}finally{
    $r|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $PackageDirectory 'C1-prepare.json') -Encoding UTF8
}
