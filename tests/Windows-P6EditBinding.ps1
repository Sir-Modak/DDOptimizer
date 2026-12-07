[CmdletBinding()]
param([string]$RunDirectory,[string]$PackageDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/ReferencePlan.ps1')
$env:DD_P5_TOKEN=$null
[void][IO.Directory]::CreateDirectory($PackageDirectory)
$r=[ordered]@{Schema=1;Status='failed';ReadOnly=$true;EditorLaunched=$false;InstallationModified=$false;ArchiveModified=$false;Methods=@();Fields=@()}
try{
    $i=Find-DDInstallation
    $r.GameSHA256=$i.GameHash
    if($i.GameHash -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or
       (Get-DDHash (Get-DDSafePath $i.Root $script:DDPlugin)) -cne '00569D1ED89F9DB2C38A5BC32FA80730980558D75FE4BF85B29231BEC30D3A36' -or (Get-DDLoaderState $i.Root) -ne 'Pinned'){throw 'binding-installation-identity'}
    $archive=Join-Path (Join-Path ([IO.Path]::GetTempPath()) 'ddoptimizer-ab-bab426d38e564e329f69b505b286ce64') 'saved-edit.ddstory'
    Assert-DDDirectoryTree (Split-Path -Parent $archive)
    if((Get-DDHash $archive) -cne '8E0FA21C9DF35007811AA9458FA994202D83409E6101F19C7EBFAD06C5020A97'){throw 'binding-archive-identity'}
    $r.ArchiveSHA256=Get-DDHash $archive
    $r.ArchiveBytes=(Get-Item -LiteralPath $archive).Length
    $reference=Read-DDReferencePlan (Split-Path -Parent $PSScriptRoot) $i
    $r.ReferenceAssetsVerified=$reference.Lines.Count
    [void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Get-DDSafePath $i.Root 'BepInEx/core/Mono.Cecil.dll')))
    $assembly=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($i.Assembly)
    try{
        $types=@($assembly.MainModule.GetTypes())
        $prop=$types|Where-Object FullName -ceq 'DynamicDungeons.Props.PropSprite'
        if(@($prop).Count -ne 1){throw 'binding-propsprite-type'}
        $r.Fields=@(foreach($t in $types|Where-Object {$_.FullName -match '^DynamicDungeons\.Props\.(?:PropSprite|Prop)$'}){
            foreach($f in $t.Fields){$f.FullName}
        })
        foreach($t in $types){
            $isProp=$t.FullName -match '^DynamicDungeons\.Props\.(?:PropSprite|Prop(?:`1)?)(?:/|$)'
            $isLoaded=$t.FullName -match '^DynamicDungeons\.FileHandling\.LoadedFiles\.LoadedSprite(?:/|$)'
            $isStory=$t.FullName -match '^DynamicDungeons\.Stories\.Story(?:/|$)'
            $isLoader=$t.FullName -match '^DynamicDungeons\.FileHandling\.OpenFileHandler(?:/|$)'
            if(-not($isProp -or $isLoaded -or $isStory -or $isLoader)){continue}
            foreach($m in $t.Methods){
                if(-not $m.HasBody){continue}
                $refs=@($m.Body.Instructions|Where-Object {$_.Operand -is [Mono.Cecil.MethodReference] -or $_.Operand -is [Mono.Cecil.FieldReference]}|ForEach-Object {$_.Operand.FullName})
                $relevant=($isProp -and ($m.Name -match 'MainAsset|Sprite|LoadAsset|FromDataClass|ToDataClass|Initialize|Dispose|Destroy|Asset|Loaded' -or @($refs|Where-Object {$_ -match 'LoadedSprite|::get_MainAsset|::set_Sprite'}).Count)) -or
                    ($isStory -and ($m.Name -match 'FromDataClass|GetProps|LoadProp' -or @($refs|Where-Object {$_ -match 'Prop::LoadAsset|PropSprite::|Prop::FromDataClass'}).Count)) -or
                    ($isLoader -and ($m.Name -match '^(Load|HandleSpriteLoading|CreateOrUpdateLoadedSprite)$|<HandleSpriteLoading>|<Load>b__')) -or
                    ($isLoaded -and $m.Name -match 'ctor|CreateProp|Refresh|Content|Sprite')
                if(-not $relevant){continue}
                if($r.Methods.Count -ge 100 -or $m.Body.Instructions.Count -gt 1000){continue}
                $flow=@(foreach($op in $m.Body.Instructions){
                    $value=$null
                    if($op.Operand -is [Mono.Cecil.MemberReference]){$value=$op.Operand.FullName}
                    elseif($op.Operand -is [Mono.Cecil.Cil.Instruction]){$value='IL_'+$op.Operand.Offset.ToString('X4')}
                    elseif($op.Operand -is [Mono.Cecil.Cil.Instruction[]]){$value=@($op.Operand|ForEach-Object {'IL_'+$_.Offset.ToString('X4')})}
                    elseif($op.Operand -is [ValueType]){$value=$op.Operand}
                    elseif($op.Operand -is [Mono.Cecil.Cil.VariableDefinition] -or $op.Operand -is [Mono.Cecil.ParameterDefinition]){$value=$op.Operand.Index}
                    elseif($op.Operand -is [string]){$value=if($op.Operand -match '^[A-Za-z][A-Za-z0-9 _.-]{0,80}$'){$op.Operand}else{'literal-redacted'}}
                    @{At=$op.Offset;Op=$op.OpCode.Name;Operand=$value}
                })
                $r.Methods+=@(@{Method=$m.FullName;Flow=$flow})
            }
        }
        if(-not @($r.Methods|Where-Object Method -match 'Prop(?:`1)?::get_MainAsset').Count){throw 'binding-getter-unavailable'}
    }finally{$assembly.Dispose()}
    if((Get-DDHash $archive) -cne $r.ArchiveSHA256 -or (Get-DDHash $i.Assembly) -cne $r.GameSHA256){throw 'binding-input-changed'}
    $r.Status='native-binding-inspected'
}catch{
    $msg=$_.Exception.Message
    $r.Reason=if($msg -cmatch '^binding-[a-z-]+$'){$msg}else{$_.Exception.GetType().Name}
    throw 'binding-inspection-failed'
}finally{
    $r|ConvertTo-Json -Depth 14|Set-Content -LiteralPath (Join-Path $PackageDirectory 'binding-native.json') -Encoding UTF8
}
