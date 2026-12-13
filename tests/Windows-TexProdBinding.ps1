$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/source-collector/MethodBody.ps1')
Assert-DDWindows
if($env:GITHUB_REF -cne 'refs/heads/experiment/static-texture-memory' -or $env:COMPUTERNAME -ine 'DESKTOP-CR6BKMP' -or $env:GITHUB_RUN_ATTEMPT -ne '1'){throw 'tex-prod-binding-guard'}
$i=Find-DDInstallation
if($i.GameHash -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or (Get-DDLoaderState $i.Root) -ne 'Pinned'){throw 'tex-prod-binding'}
$stock=Get-DDSafePath (Join-Path ([IO.Path]::GetTempPath()) 'ddoptimizer-tex-prepared-49163052981') 'group.tsv'
if((Get-DDHash $stock) -cne '60B0F2B03151D81299D2D46C5271A37FABE69CBC8742E4D33A726AF01415DBC8'){throw 'tex-prod-stock'}
$rows=[IO.File]::ReadAllLines($stock)
if($rows.Length -ne 8){throw 'tex-prod-count'}
foreach($line in $rows){
 $a=$line.Split([char]9);$full=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($a[3]))
 $prefix=Join-Path $i.Root 'dlc\1695440\Default - Backgrounds\'
 if(-not $full.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or $a[1] -cne 'background' -or $a[2] -cne 'DLC'){throw 'tex-prod-source'}
 $relative=$full.Substring($prefix.Length)
 # Exact stock basename is unnecessary for product identity: length/hash and native root/category.
 if($relative.Contains('\') -or $relative.Contains('/') -or [IO.Path]::GetExtension($relative) -notin @('.jpg','.jpeg','.png')){throw 'tex-prod-scope'}
 Write-Output ('TEX_PROD_STOCK '+([ordered]@{Id=$a[0];Width=[int]$a[4];Height=[int]$a[5];Length=[long]$a[9];SHA256=$a[10];Extension=[IO.Path]::GetExtension($relative).ToLowerInvariant();Proof=$a[11]}|ConvertTo-Json -Compress))
}
[void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Get-DDSafePath $i.Root 'BepInEx/core/Mono.Cecil.dll')))
$a=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($i.Assembly)
try{
 $all=@($a.MainModule.GetTypes())
 $types=@($all|Where-Object {$_.FullName -match '^DynamicDungeons\.FileHandling\.(OpenFileHandler(?:/.*)?|LoadedFiles\.Loaded(Sprite|File)(?:\x60\d)?|LoadedFiles\.LoadedAsset(?:\x60\d)?)$'})
 foreach($t in $types){
  $methods=@(foreach($m in $t.Methods){if($m.HasBody -and $m.Name -match '^(CreateOrUpdateLoadedSprite|<HandleSpriteLoading>b__0|LoadAllFromCache|Refresh|Dispose|get_Asset|get_Thumbnail|get_Path|get_LastModifiedTime|get_Instance|\.ctor)$'){
   [ordered]@{Method=$m.FullName;Bytes=$m.Body.CodeSize;SHA256=Get-DDMethodBodyHash $i.Assembly $m.RVA $m.Body.CodeSize;Calls=@($m.Body.Instructions|Where-Object {$_.Operand -is [Mono.Cecil.MethodReference] -or $_.Operand -is [Mono.Cecil.FieldReference]}|ForEach-Object {$_.Operand.FullName})}
  }})
  if($methods.Count){Write-Output ('TEX_PROD_BIND '+([ordered]@{Type=$t.FullName;Base=$t.BaseType.FullName;Fields=@($t.Fields|ForEach-Object {$_.FieldType.FullName+' '+$_.Name});Methods=$methods}|ConvertTo-Json -Depth 6 -Compress))}
 }
}finally{$a.Dispose()}
