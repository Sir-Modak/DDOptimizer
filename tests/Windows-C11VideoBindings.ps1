[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
$env:DD_P5_TOKEN=$null
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$r=[ordered]@{Schema=1;Status='failed';Revision=$env:GITHUB_SHA;EditorLaunched=$false;InstallationModified=$false;Types=@();Callsites=@()}
try{
    $i=Find-DDInstallation
    $r.GameSHA256=$i.GameHash
    $r.RuntimeSHA256=Get-DDHash (Get-DDSafePath $i.Root $script:DDPlugin)
    if($i.GameHash -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or
       $r.RuntimeSHA256 -cne '00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36'){throw 'c11-identity'}
    $av=Join-Path (Split-Path -Parent $i.Assembly) 'AVProVideo.Runtime.dll'
    $r.AVProSHA256=Get-DDHash $av
    if($r.AVProSHA256 -cne '54BE3F29182EBA34D30D945D71CD39F32AC4233A725F2F2174A1E9F9E1452D23'){throw 'c11-avpro-identity'}
    [void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Get-DDSafePath $i.Root 'BepInEx/core/Mono.Cecil.dll')))
    foreach($file in @($i.Assembly,$av)){
        $a=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($file)
        try{
            foreach($t in $a.MainModule.GetTypes()){
                $dd=$t.FullName -match '^DynamicDungeons\.Props\.PropVideo(?:Unity)?(?:/|$)'
                $avp=$t.FullName -match '^RenderHeads\.Media\.AVProVideo\.(?:WindowsMediaPlayer|MediaPlayer|BaseMediaPlayer|IMediaInfo|IMediaControl|ITextureProducer|Resampler)(?:$|/(?:OptionsWindows|<.*(?:Render|Open|Update).*|Native)(?:/|$))'
                $output=$t.FullName -match '^DynamicDungeons\.MultiWindowSystem\.'
                if(-not($dd -or $avp -or $output)){continue}
                $mrows=@()
                foreach($m in $t.Methods){
                    $refs=if($m.HasBody){@($m.Body.Instructions|Where-Object {$_.Operand -is [Mono.Cecil.MemberReference]}|ForEach-Object {$_.Operand.FullName})}else{@()}
                    $relevant=$dd -or ($avp -and ($m.Name -match 'UpdateTexture|GetPlayerDescription|GetDecoderPerformance|GetVideoDisplayRate|IsPlaybackStalled|GetTextureFrameCount|SupportsTextureFrameCount|^OpenMedia|^CreateMediaPlayer|^Update$|^LateUpdate$|^Render$|^RenderCoroutine$|^MoveNext$|^Pause$|^Play$|^Seek$|^Set.*(?:Option|Flag)|^\.ctor$|^get_(?:Control|Info|TextureProducer|PlatformOptionsWindows|UseResampler)|^GetTexture$|^Update.*Resampl' -or ($t.FullName -match 'OptionsWindows$'))) -or
                       ($output -and ($m.Name -match 'Camera|Display|Update|Render|Awake|Start|Enable' -or @($refs|Where-Object {$_ -match 'UnityEngine.Camera::|UnityEngine.Display::'}).Count))
                    if(-not $relevant){continue}
                    $flow=@()
                    if($m.HasBody -and $m.Body.Instructions.Count -le 1800){
                        $flow=@(foreach($op in $m.Body.Instructions){
                            $v=$null
                            if($op.Operand -is [Mono.Cecil.MemberReference]){$v=$op.Operand.FullName}
                            elseif($op.Operand -is [Mono.Cecil.Cil.Instruction]){$v='IL_'+$op.Operand.Offset.ToString('X4')}
                            elseif($op.Operand -is [Mono.Cecil.Cil.Instruction[]]){$v=@($op.Operand|ForEach-Object {'IL_'+$_.Offset.ToString('X4')})}
                            elseif($op.Operand -is [Mono.Cecil.Cil.VariableDefinition] -or $op.Operand -is [Mono.Cecil.ParameterDefinition]){$v=$op.Operand.Index}
                            elseif($op.Operand -is [ValueType]){$v=$op.Operand}
                            elseif($op.Operand -is [string]){$v=if($op.Operand -cmatch '^[A-Za-z0-9 _.-]{1,100}$'){$op.Operand}else{'literal-redacted'}}
                            @{At=$op.Offset;Op=$op.OpCode.Name;Operand=$v}
                        })
                    }
                    $mrows+=@(@{Signature=$m.FullName;HasBody=$m.HasBody;Flow=$flow;Calls=$refs})
                }
                $r.Types+=@(@{Type=$t.FullName;Fields=@($t.Fields|ForEach-Object FullName);Signatures=@($t.Methods|ForEach-Object FullName);Methods=$mrows})
            }
            # Identify the specific owners of video-presentation calls only;
            # do not export unrelated method bodies or all game metadata.
            foreach($t in $a.MainModule.GetTypes()|Where-Object {$_.FullName -match '^DynamicDungeons\.Props\.PropVideo|^RenderHeads\.Media\.AVProVideo\.'}){
                foreach($m in $t.Methods|Where-Object HasBody){
                    $calls=@($m.Body.Instructions|Where-Object {$_.Operand -is [Mono.Cecil.MethodReference] -and $_.Operand.FullName -match '::(?:GetNativeTexturePtr|UpdateExternalTexture|Blit|CopyTexture|set_sendFrameReadyEvents|add_frameReady|remove_frameReady|set_mainTexture|SetTexture)\('}|ForEach-Object {$_.Operand.FullName})
                    if($calls.Count){$r.Callsites+=@(@{Method=$m.FullName;Calls=$calls})}
                }
            }
        }finally{$a.Dispose()}
    }
    if(-not @($r.Types|Where-Object Type -ceq 'DynamicDungeons.Props.PropVideoUnity').Count -or -not @($r.Types|Where-Object Type -ceq 'RenderHeads.Media.AVProVideo.WindowsMediaPlayer').Count){throw 'c11-binding-missing'}
    $r.Status='video-bindings-inspected'
}finally{
    $r|ConvertTo-Json -Depth 12|Set-Content -LiteralPath (Join-Path $PackageDirectory 'C1-video-bindings.json') -Encoding UTF8
}
