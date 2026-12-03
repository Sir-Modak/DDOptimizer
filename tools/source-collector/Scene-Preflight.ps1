[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory, [string]$BepInExZip)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../scripts/Common.ps1')

# Read-only preparation: no editor process, Steam launch, installation writes,
# source copies, profile changes or publication of any media / personal paths.
function Get-SceneAssetPath([string]$Root, [string]$Relative) {
    if ([IO.Path]::IsPathRooted($Relative) -or $Relative -match '[:\x00-\x1f]' -or
        @($Relative -split '[\\/]' | Where-Object { $_ -in @('', '.', '..') }).Count) {
        throw 'invalid-relative-path'
    }
    $prefix = [IO.Path]::GetFullPath($Root).TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
    $full = [IO.Path]::GetFullPath((Join-Path $Root $Relative))
    if (-not $full.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'path-escape' }
    Assert-DDDirectoryTree (Split-Path -Parent $full)
    $info = Get-Item -LiteralPath $full -Force
    if ($info.PSIsContainer -or ($info.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'not-plain-file'
    }
    $full
}
function Read-SceneJson([string]$Path) {
    Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
}
function Equal-SceneValue($Left,$Right) {
    (ConvertTo-Json -InputObject $Left -Compress -Depth 20) -ceq (ConvertTo-Json -InputObject $Right -Compress -Depth 20)
}

$installation = Find-DDInstallation
$output = [IO.Path]::GetFullPath($OutputDirectory)
if (Test-Path -LiteralPath $output) { throw 'scene-output-exists' }
$gamePrefix = $installation.Root.TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
if ($output -eq $installation.Root -or $output.StartsWith($gamePrefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'scene-output-in-game' }
Assert-DDDirectoryTree (Split-Path -Parent $output)
[void][IO.Directory]::CreateDirectory($output)
# One read-only classification of the completed reference trial. Never export log lines.
$log = Get-DDSafePath $installation.Root 'BepInEx/LogOutput.log'
$evidence = [ordered]@{ Run = 47151467301; Status = 'unavailable'; Exceptions = @() }
if (Test-Path -LiteralPath $log -PathType Leaf) {
    $modified = (Get-Item -LiteralPath $log).LastWriteTimeUtc
    $first = [DateTimeOffset]::Parse('2026-12-03T16:40:50Z').UtcDateTime
    $last = [DateTimeOffset]::Parse('2026-12-03T16:41:10Z').UtcDateTime
    if ($modified -ge $first -and $modified -le $last) {
        $tail = @(Get-Content -LiteralPath $log -Tail 2400)
        if (@($tail | Where-Object { $_ -match 'refresh-callback' }).Count) {
            $evidence.Status = 'attributed'
            $evidence.Exceptions = @(for ($i=0; $i -lt $tail.Count; $i++) {
                $type = [regex]::Match($tail[$i], '\b(?:NullReferenceException|MissingReferenceException|InvalidOperationException|ArgumentException|ObjectDisposedException)\b').Value
                if (!$type) { continue }
                $stack = $tail[$i..([Math]::Min($i+15,$tail.Count-1))] -join " "
                if ($stack -notmatch 'LoadedVideoUrl[.:]+ProcessFrame') { continue }
                $frames = @([regex]::Matches($stack,'\b(?:DragableLoadedFile|PropVideoUnity|PropVideo|LoadedVideoUrl|BasePropInspector|PropBase|Prop|LayoutRebuilder|CatalogLayoutPatch|CatalogTexturePatch)[.:]+(?:OnRefresh|OnLoadedFileRefreshed|ShowFirstFramePlaceholder|ProcessFrame|ForceRebuildLayoutImmediate|BeginOpenMedia|UpdateInspectors|AfterFrame|Refresh)\b') |
                    ForEach-Object Value | Select-Object -Unique)
                [ordered]@{ Type=$type; Frames=$frames }
            }) | Select-Object -First 12
        }
    }
}
$evidence | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $output 'scene-preflight.json') -Encoding UTF8
Write-Output ($evidence | ConvertTo-Json -Depth 6 -Compress)
return

$repoSpec = Read-SceneJson (Join-Path $PSScriptRoot '../benchmark/fixed-workload.json')
$service = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'DDOptimizer/BenchmarkAssets'
$stage = 'service-manifest'
$assetId = $null
$verified = @()
$check = 'blocked'
$failure = $null
try {
    Assert-DDDirectoryTree $service
    $manifestPath = Get-SceneAssetPath $service 'workload.json'
    $specPath = Get-SceneAssetPath $service 'fixed-workload.json'
    $manifest = Read-SceneJson $manifestPath
    $serviceSpec = Read-SceneJson $specPath
    if ($manifest.SchemaVersion -ne 1 -or $manifest.SpecSHA256 -cne (Get-DDHash $specPath) -or
        -not (Equal-SceneValue $repoSpec $serviceSpec) -or
        $manifest.SelectionPolicy -cne 'fixed-no-substitution' -or
        -not (Equal-SceneValue $manifest.Catalog $repoSpec.Catalog) -or
        -not (Equal-SceneValue $manifest.Phases $repoSpec.Phases) -or
        @($manifest.Assets).Count -ne @($repoSpec.Assets).Count) { throw 'manifest-mismatch' }
    $stage = 'asset-integrity'
    foreach ($asset in $repoSpec.Assets) {
        $assetId = $asset.Id
        $rows = @($manifest.Assets | Where-Object Id -CEQ $assetId)
        if ($rows.Count -ne 1) { throw 'asset-id-mismatch' }
        $entry = $rows[0]
        foreach ($property in $asset.PSObject.Properties) {
            if (-not (Equal-SceneValue $property.Value $entry.($property.Name))) { throw 'asset-spec-mismatch' }
        }
        $expected = 'media\' + $assetId + '\' + [IO.Path]::GetFileName($asset.RelativePath)
        if ($entry.ServiceRelativePath -cne $expected -or $entry.SHA256 -cnotmatch '^[A-F0-9]{64}$') { throw 'asset-path-or-hash-mismatch' }
        $file = Get-SceneAssetPath $service $expected
        if ((Get-Item -LiteralPath $file).Length -ne [long]$asset.ExpectedBytes -or (Get-DDHash $file) -cne $entry.SHA256) {
            throw 'asset-copy-mismatch'
        }
        $sourceStatus = 'external-copy-verified'
        if ($asset.Source -ceq 'DLC') {
            $source = Get-SceneAssetPath (Join-Path $installation.Root 'dlc') $asset.RelativePath
            if ((Get-Item -LiteralPath $source).Length -ne [long]$asset.ExpectedBytes -or (Get-DDHash $source) -cne $entry.SHA256) {
                throw 'dlc-original-mismatch'
            }
            $sourceStatus = 'dlc-identical'
        }
        $verified += [ordered]@{ Id = $assetId; Bytes = [long]$asset.ExpectedBytes; SHA256 = $entry.SHA256; Status = $sourceStatus }
    }
    $check = 'verified'
    $stage = $null
    $assetId = $null
} catch {
    $failure = $_.Exception.Message
    if ($failure -cnotmatch '^[a-z][a-z-]{2,63}$') { $failure = $_.Exception.GetType().Name }
}

# Read only Cecil metadata; no loading the game assembly into the CLR.
$work = New-DDWorkDirectory
$bindingStatus = 'blocked'
$bindingError = $null
$types = @()
try {
    $loader = Expand-DDLoader $work $BepInExZip
    [void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Join-Path $loader 'BepInEx/core/Mono.Cecil.dll')))
    $assembly = [Mono.Cecil.AssemblyDefinition]::ReadAssembly($installation.Assembly)
    try {
        $core = @('SaveFileStorage','CampaignData','StoryHeaderUI','StoryMainUI','CampaignLoader','OpenFileHandler',
            'DragableLoadedFile','LoadedFile','LoadedVideoUrl','LoadedSprite','PropVideo','BaseProp','LoadedFilesVisualizer','HoverMouseMenu','ConfirmExitOnApplication','Prop','PropSprite','PropFactory','PropBuilder','Story','Campaign','StoryHeader','StoryHeaderData','DDSceneManager','VideoPropData','SpritePropData','PropVideoData','PropSpriteData','PropVideoUnity','GlobalData','GridData','PostProcessingData','ImageEffectSprite','PathToAssetAttribute','PathToAssetExplorer')
        $methodPattern = 'Create|Load|Open|Save|Close|Add|Set|Apply|Start|Play|Loop|Drag|Drop|Background|Weather|Overlay|Story|Campaign|Scale|Position|Resolution|Ready|Remove|Delete|Dispose|ForceQuit|ToDataClass|FromDataClass|ApplyData|OnPointerClick|GenerateThumbnail|MoveNext|Dirty|Bounds|get_|set_'
        $selected = @($assembly.MainModule.GetTypes() | Where-Object {
            $_.Name -in $core -or ($_.Name -match '^<(?:DelayOverlay|GenerateThumbnailSequentially|LoadAssetsInCurrentSaveFile|SelectLoading|HandleVideoLoading|HandleSpriteLoading)>' -and $_.FullName -match '^DynamicDungeons\.') -or ($_.Name -match 'Background|Weather|StoryData|StoryScene|StoryMatrix|PropData|SceneData|SaveFile|StoryLoader|Overlay' -and
            $_.Name -notmatch '[<>]' -and $_.FullName -match '^DynamicDungeons\.')
        } | Sort-Object FullName)
        if ($selected.Count -gt 120) { throw 'too-many-scene-types' }
        foreach ($type in $selected) {
            $methods = @(foreach ($method in $type.Methods) {
                if ($method.Name -notmatch $methodPattern -and $method.Name -ne '.ctor') { continue }
                if ($method.Name -match '[<>]') { continue }
                $calls = @()
                if ($method.HasBody) {
                    $calls = @($method.Body.Instructions | Where-Object { $_.Operand -is [Mono.Cecil.MethodReference] } |
                        ForEach-Object { [string]$_.Operand.FullName } | Select-Object -Unique)
                }
                [ordered]@{
                    Signature = [string]$method.FullName
                    Public = [bool]$method.IsPublic
                    Static = [bool]$method.IsStatic
                    Parameters = @($method.Parameters | ForEach-Object { [ordered]@{ Name = [string]$_.Name; Type = [string]$_.ParameterType.FullName } })
                    Calls = @($calls | Select-Object -First 80)
                    CallsTruncated = ($calls.Count -gt 80)
                    Flow = @(if ($method.HasBody -and ($method.Name -in @('MoveNext','GenerateThumbnailSequentially','GenerateThumbnail','SetOverlay','DelayOverlay','OnPointerClick','ToDataClass','CreateProp','CreateSaveFile','SetBackground','CreateOrUpdateLoadedVideo','Load','SelectLoading') -or $type.Name -in @('StoryHeaderData','PropVideoData','PropSpriteData','VideoPropData','SpritePropData'))) {
                        foreach ($i in $method.Body.Instructions | Select-Object -First 700) {
                            $operand = $i.Operand
                            $safe = if ($operand -is [Mono.Cecil.MethodReference] -or $operand -is [Mono.Cecil.FieldReference] -or $operand -is [Mono.Cecil.TypeReference]) { [string]$operand.FullName }
                                elseif ($operand -is [Mono.Cecil.Cil.Instruction]) { 'IL_{0:X4}' -f $operand.Offset }
                                elseif ($operand -is [Mono.Cecil.Cil.VariableDefinition] -or $operand -is [Mono.Cecil.ParameterDefinition]) { [string]$operand.Index }
                                elseif ($operand -is [string]) { '[literal-redacted]' }
                                elseif ($operand -is [ValueType]) { [string]$operand }
                                else { $null }
                            [ordered]@{ At = $i.Offset; Op = $i.OpCode.Name; Operand = $safe }
                        }
                    })
                }
            })
            $types += [ordered]@{
                Type = [string]$type.FullName
                Base = if ($type.BaseType) { [string]$type.BaseType.FullName } else { $null }
                Fields = @($type.Fields | Where-Object { $_.Name -notmatch '[<>]' } | ForEach-Object { [ordered]@{ Name = [string]$_.Name; Type = [string]$_.FieldType.FullName; Public = [bool]$_.IsPublic; Static = [bool]$_.IsStatic } })
                Methods = $methods
            }
        }
        $bindingStatus = 'verified-metadata'
    } finally { $assembly.Dispose() }
    if ((Get-DDHash $installation.Assembly) -cne $installation.GameHash) { throw 'assembly-changed' }
} catch {
    $bindingStatus = 'blocked'
    $bindingError = $_.Exception.GetType().Name
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
$report = [ordered]@{
    Schema = 1; GameSHA256 = $installation.GameHash; SteamBuildId = $installation.BuildId
    Workload = [ordered]@{ Status = $check; FailureStage = $stage; AssetId = $assetId; Reason = $failure; Assets = $verified }
    Bindings = [ordered]@{ Status = $bindingStatus; Reason = $bindingError; Types = $types }
}
$json = ConvertTo-Json -InputObject $report -Depth 12
if ([Text.Encoding]::UTF8.GetByteCount($json) -gt 8388608) { throw 'scene-report-too-large' }
[IO.File]::WriteAllText((Join-Path $output 'scene-preflight.json'), $json, [Text.UTF8Encoding]::new($false))
Write-Output ('Scene preflight: ' + $check + '; verified assets: ' + $verified.Count + '; stage: ' + $stage + '; id: ' + $assetId + '; reason: ' + $failure)
Write-Output ('Scene bindings: ' + $bindingStatus + '; types: ' + $types.Count + '; reason: ' + $bindingError)
