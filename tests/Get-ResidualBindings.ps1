[CmdletBinding()]
param($Installation,[string]$Core,[string]$Output)
$ErrorActionPreference='Stop'
# Targeted installed managed IL, no full game scan. Only method names/calls,
# no literals, paths, original binaries or private data in evidence.
$cecil=Join-Path $Core 'Mono.Cecil.dll'
if(-not (Test-Path -LiteralPath $cecil)){throw 'residual-cecil-missing'}
[void][Reflection.Assembly]::LoadFrom($cecil)
$game=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($Installation.Assembly)
$av=$null
try{
    $prop=$game.MainModule.GetType('DynamicDungeons.Props.PropVideo')
    $field=@($prop.Fields|Where-Object Name -eq 'videoPlayer')
    if($field.Count -ne 1 -or $field[0].FieldType.FullName -ne 'RenderHeads.Media.AVProVideo.MediaPlayer'){throw 'residual-avpro-field'}
    $name=$field[0].FieldType.Scope.Name
    if($name -cnotmatch '^[A-Za-z0-9_.-]+$'){throw 'residual-avpro-scope'}
    $path=Join-Path (Split-Path -Parent $Installation.Assembly) ($name+'.dll')
    $av=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($path)
    $avType=$av.MainModule.GetType($field[0].FieldType.FullName)
    $types=@($prop,$game.MainModule.GetType('DynamicDungeons.Props.PropVideoUnity'),$avType)
    $methods=@(foreach($type in $types){
        if(-not $type){continue}
        foreach($m in @($type.Methods|Where-Object {$_.Name -in @('OnDestroy','OnDisable','OnApplicationQuit','CloseMedia','Dispose','HideFirstFramePlaceholder','ShowFirstFramePlaceholder','OnVideoReady','BeginOpenMedia')})){
            [ordered]@{Type=$type.FullName;Method=$m.FullName;Body=$m.HasBody;Calls=@(if($m.HasBody){foreach($ins in $m.Body.Instructions){if($ins.Operand -is [Mono.Cecil.MethodReference]){$ins.Operand.FullName}}})}
        }
    })
    [ordered]@{GameSHA256=$Installation.GameHash;AVProAssembly=$av.Name.Name;AVProVersion=[string]$av.Name.Version;AVProSHA256=Get-DDHash $path;Methods=$methods}|ConvertTo-Json -Depth 6|Set-Content -LiteralPath $Output -Encoding UTF8
}finally{if($av){$av.Dispose()};$game.Dispose()}
