$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
Assert-DDWindows
if($env:GITHUB_REF -cne 'refs/heads/experiment/static-texture-memory' -or $env:COMPUTERNAME -ine 'DESKTOP-CR6BKMP' -or $env:GITHUB_RUN_ATTEMPT -ne '1'){throw 'tex-panel-guard'}
$i=Find-DDInstallation
if($i.GameHash -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or (Get-DDLoaderState $i.Root) -ne 'Pinned'){throw 'tex-panel-binding'}
[void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Get-DDSafePath $i.Root 'BepInEx/core/Mono.Cecil.dll')))
$a=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($i.Assembly)
try{
 $types=@($a.MainModule.GetTypes()|Where-Object {$_.FullName -match '^(Michsky\.UI\.ModernUIPack\.WindowManager(?:/.*)?|UIMisc\.StoryMainUI|DynamicDungeons\.FileHandling\.UI\.LoadedFilesVisualizer)$'})
 foreach($t in $types){
  $methods=@(foreach($m in $t.Methods){if($m.HasBody -and ($m.Name -match 'Library|Tab|Toggle|Select|Show|Open|Click|Switch|Awake|Start|State|SetActive' -or $t.FullName -match 'WindowManager')){
   if($m.Body.Instructions.Count -gt 300){continue}
   [ordered]@{Method=$m.FullName;Calls=@($m.Body.Instructions|Where-Object {$_.Operand -is [Mono.Cecil.MethodReference] -or $_.Operand -is [Mono.Cecil.FieldReference]}|ForEach-Object {$_.Operand.FullName})}
  }})
  if($methods.Count){Write-Output ('TEX_PANEL '+([ordered]@{Type=$t.FullName;Fields=@($t.Fields|ForEach-Object {$_.FieldType.FullName+' '+$_.Name});Methods=$methods}|ConvertTo-Json -Depth 6 -Compress))}
 }
}finally{$a.Dispose()}
