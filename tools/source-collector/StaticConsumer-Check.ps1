[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../../scripts/Common.ps1')
$installation=Find-DDInstallation
$work=New-DDWorkDirectory
$stage='loader'
$report=[ordered]@{Schema=1;Status='incomplete';GameSHA256=$installation.GameHash;SteamBuildId=$installation.BuildId;EditorLaunched=$false;InstallationModified=$false;ProfileModified=$false;RuntimeModified=$false;PrefabDataRead=$false;Reason=$null}
# Only the static sprite path, CPU texture access, and UI hit test.
# No file contents from campaigns or libraries, no prefab name enumeration.
function Get-Flow($m){
    if(-not $m.HasBody){return @()}
    if($m.Body.Instructions.Count -gt 1800){throw 'research-static-body-limit'}
    @(foreach($i in $m.Body.Instructions){
        $op=$i.Operand
        $safe=if($op -is [Mono.Cecil.MethodReference] -or $op -is [Mono.Cecil.FieldReference] -or $op -is [Mono.Cecil.TypeReference]){[string]$op.FullName}
        elseif($op -is [Mono.Cecil.Cil.Instruction]){'IL_{0:X4}' -f $op.Offset}
        elseif($op -is [Mono.Cecil.Cil.Instruction[]]){@($op|ForEach-Object{'IL_{0:X4}' -f $_.Offset})}
        elseif($op -is [Mono.Cecil.Cil.VariableDefinition] -or $op -is [Mono.Cecil.ParameterDefinition]){[string]$op.Index}
        elseif($op -is [string]){'[literal-redacted]'}
        elseif($op -is [ValueType]){[Convert]::ToString($op,[Globalization.CultureInfo]::InvariantCulture)}
        else{$null}
        [ordered]@{At=$i.Offset;Op=$i.OpCode.Name;Operand=$safe}
    })
}
function Get-MethodRecord($m,[string]$reason){
    [ordered]@{Method=$m.FullName;Token=('{0:X8}' -f $m.MetadataToken.ToInt32());Reason=$reason;Body=$m.HasBody;Flow=@(Get-Flow $m)}
}
$game=$null;$ui=$null
try{
    $loader=Expand-DDLoader $work
    [void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Join-Path $loader 'BepInEx/core/Mono.Cecil.dll')))
    $stage='game-static-consumers'
    $game=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($installation.Assembly)
    $all=@($game.MainModule.GetTypes())
    $handler=$game.MainModule.GetType('DynamicDungeons.FileHandling.OpenFileHandler')
    $target=@($handler.Methods|Where-Object {$_.Name -ceq 'CreateOrUpdateLoadedSprite' -and $_.Parameters.Count -eq 4})
    if($target.Count -ne 1 -or $target[0].ReturnType.FullName -cne 'DynamicDungeons.FileHandling.LoadedFiles.LoadedSprite'){throw 'research-static-signature'}
    $report.Target=$target[0].FullName
    # Match only direct references to potential CPU data/readability sinks and
    # known loaded-sprite publication / consumer APIs, not generic IL export.
    $cpuPattern='UnityEngine\.(?:Texture2D|Texture|ImageConversion|Experimental\.Rendering\.GraphicsFormatUtility)::(?:GetPixel\w*|GetRawTextureData|GetPixelData|GetRawTextureData\w*|Encode\w+|ReadPixels|SetPixel\w*|LoadRawTextureData|SetPixelData|Reinitialize|Resize|Apply|GetNativeTexturePtr|get_isReadable|LoadImage)(?:\(|<)'
    $uiPattern='UnityEngine\.UI\.Image::(?:get_alphaHitTestMinimumThreshold|set_alphaHitTestMinimumThreshold|IsRaycastLocationValid)\('
    $spritePattern='UnityEngine\.Sprite::(?:get_texture|get_packed|get_textureRect|OverrideGeometry|OverridePhysicsShape|GetPhysicsShape\w*)\('
    $ownerPattern='DynamicDungeons\.FileHandling\.LoadedFiles\.Loaded(?:Sprite|File[^:]*)::(?:get_Asset|get_Thumbnail|Refresh|LoadAsset|Dispose|CreateProp|get_Path)\('
    $cpu=@();$uiHits=@();$consumers=@();$methods=@()
    foreach($type in $all){
        foreach($m in $type.Methods){
            if(-not $m.HasBody){continue}
            $calls=@($m.Body.Instructions|Where-Object {$_.Operand -is [Mono.Cecil.MethodReference]})
            $hits=@($calls|Where-Object {$_.Operand.FullName -match $cpuPattern})
            $uh=@($calls|Where-Object {$_.Operand.FullName -match $uiPattern})
            $sh=@($calls|Where-Object {$_.Operand.FullName -match $spritePattern -or $_.Operand.FullName -match $ownerPattern -or $_.Operand.FullName -ceq $target[0].FullName})
            if($hits.Count){$cpu+=@([ordered]@{Method=$m.FullName;Hits=@($hits|ForEach-Object{[ordered]@{At=$_.Offset;Target=$_.Operand.FullName}})})}
            if($uh.Count){$uiHits+=@([ordered]@{Method=$m.FullName;Hits=@($uh|ForEach-Object{[ordered]@{At=$_.Offset;Target=$_.Operand.FullName}})})}
            if($sh.Count){$consumers+=@([ordered]@{Method=$m.FullName;Hits=@($sh|ForEach-Object{[ordered]@{At=$_.Offset;Target=$_.Operand.FullName}})})}
            $scope=$type.FullName
            $selected=($scope -match '^DynamicDungeons\.FileHandling\.LoadedFiles\.Loaded(?:Sprite|File(?:\x60[0-9]+)?)(?:/|$)' -and $m.Name -match 'ctor|Refresh|Reload|Dispose|CreateProp|LoadAsset|get_Asset|get_Thumbnail|SetAsset') -or
                ($scope -match '^DynamicDungeons\.FileHandling\.OpenFileHandler(?:/|$)' -and $m.Name -match 'CreateOrUpdateLoadedSprite|HandleSpriteLoading|Reload|TryGetFromCache') -or
                ($scope -match '^DynamicDungeons\.FileHandling\.FileHandler(?:/|$)' -and $m.Name -match 'LoadImage') -or
                ($scope -match '^DynamicDungeons\.Props\.PropSprite(?:/|$)' -and $m.Name -match 'Load|Refresh|Sprite|DataClass|Destroy|Update|Bind|Collider') -or
                ($scope -match '(?:DragableLoadedFile|LoadedFilesVisualizer|BasePropInspector|HoverMouseMenu)(?:/|$)' -and $m.Name -match 'Refresh|CreateDragable|SetupDragable|OnBeginDrag|OnEndDrag|Bind|SetOverlay')
            if($selected -or $hits.Count -or $uh.Count){
                $why=if($selected){'static-publication-or-consumer'}elseif($uh.Count){'ui-hit-test'}else{'cpu-texture-access'}
                $methods+=@(Get-MethodRecord $m $why)
            }
        }
    }
    $report.CpuAccess=$cpu;$report.UIAccess=$uiHits;$report.SpriteAndOwnerReferences=$consumers;$report.Methods=$methods
    $stage='ui-readability-contract'
    $uiPath=Get-DDSafePath $installation.Root "$script:DDManaged/UnityEngine.UI.dll"
    $ui=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($uiPath)
    $image=$ui.MainModule.GetType('UnityEngine.UI.Image')
    if(-not $image){throw 'research-static-ui-binding'}
    $report.UIAssemblySHA256=Get-DDHash $uiPath
    $report.ImageFields=@($image.Fields|Where-Object {$_.Name -match 'alphaHit|Sprite'}|ForEach-Object{[ordered]@{Name=$_.Name;Type=$_.FieldType.FullName;Serialized=@($_.CustomAttributes|ForEach-Object {$_.AttributeType.FullName})}})
    $report.ImageMethods=@($image.Methods|Where-Object {$_.Name -in @('IsRaycastLocationValid','get_alphaHitTestMinimumThreshold','set_alphaHitTestMinimumThreshold','set_sprite','set_overrideSprite','OnEnable','OnValidate','MapCoordinate','.ctor')}|ForEach-Object{Get-MethodRecord $_ 'ui-readability-contract'})
    if(@($report.ImageMethods|Where-Object {$_.Method -match '::IsRaycastLocationValid\('}).Count -ne 1){throw 'research-static-raycast-binding'}
    if((Get-DDHash $installation.Assembly) -cne $installation.GameHash -or (Get-DDHash $uiPath) -cne $report.UIAssemblySHA256){throw 'research-static-input-changed'}
    $report.Status='metadata-observed'
    $report.Reason='serialized-prefab-and-runtime-consumers-not-certified'
}catch{
    $report.Reason=if($_.Exception.Message -cmatch '^research-static-[a-z-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name}
}finally{
    if($ui){$ui.Dispose()};if($game){$game.Dispose()}
    Remove-Item -LiteralPath $work -Recurse -Force
}
$report.Stage=$stage
if(Test-Path -LiteralPath $OutputDirectory){throw 'research-static-output-exists'}
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$json=$report|ConvertTo-Json -Depth 10 -Compress
if([Text.Encoding]::UTF8.GetByteCount($json) -gt 8388608){throw 'research-static-report-limit'}
[IO.File]::WriteAllText((Join-Path $OutputDirectory 'scene-preflight.json'),$json,[Text.UTF8Encoding]::new($false))
Write-Output ('Static consumer evidence: '+$report.Status+'; '+$report.Reason)
if($report.Status -ne 'metadata-observed'){throw 'research-static-incomplete'}
