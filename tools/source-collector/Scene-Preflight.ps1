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

# Incident 47148212047: preserve only classified exit evidence, not raw logs.
if ($env:GITHUB_EVENT_NAME -eq 'push') {
    $from = [DateTimeOffset]::Parse('2026-12-03T16:16:45Z').LocalDateTime
    $until = [DateTimeOffset]::Parse('2026-12-03T16:17:20Z').LocalDateTime
    $events = @(foreach ($log in @('Application','System')) {
        $ids = if ($log -eq 'Application') { @(1000,1001,1002,1026) } else { @(2004,4101) }
        $records = @(Get-WinEvent -FilterHashtable @{LogName=$log; Id=$ids; StartTime=$from; EndTime=$until} -ErrorAction SilentlyContinue)
        foreach ($record in $records) {
            $message = $record.Message
            if ($log -eq 'Application' -and $message -notmatch 'Dynamic Dungeons Editor(?:\.exe)?') { continue }
            $code = [regex]::Match($message, '(?i)\b(?:0x)?(?:c0000005|c0000017|c0000409|80000003|887a0005|887a0006|887a0007)\b').Value
            $module = [regex]::Match($message, '(?i)\b(?:UnityPlayer|mono-2\.0-bdwgc|ntdll|d3d11|dxgi|AVProVideo|nvwgf2umx|atidxx64)\.dll\b').Value
            [ordered]@{ Id=$record.Id; Utc=$record.TimeCreated.ToUniversalTime().ToString('O'); ExceptionCode=$code; Module=$module }
        }
    })
    $installation = Find-DDInstallation
    $meta = Get-DDSafePath $installation.Root 'Dynamic Dungeons Editor_Data/app.info'
    $categories = [ordered]@{}
    if (Test-Path -LiteralPath $meta -PathType Leaf) {
        $identity = [IO.File]::ReadAllLines($meta)
        if ($identity.Length -ge 2 -and @($identity[0..1] | Where-Object { $_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$' }).Count -eq 0) {
            $low = Join-Path (Split-Path -Parent ([Environment]::GetFolderPath('LocalApplicationData'))) 'LocalLow'
            $parent = Join-Path (Join-Path $low $identity[0]) $identity[1]
            Assert-DDDirectoryTree $parent
            foreach ($name in @('Player.log','Player-prev.log')) {
                $file = Get-DDSafePath $parent $name
                if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { continue }
                $modified = (Get-Item -LiteralPath $file).LastWriteTimeUtc
                $tail = @(Get-Content -LiteralPath $file -Tail 160)
                $signaturePatterns = [ordered]@{
                    UnityCrashSentinel = '(?i)^Crash!+\s*$'
                    CrashHandlerInit = '(?i)CrashHandler|Crash Reporting|CrashReport'
                    AccessViolation = '(?i)Access Violation|0xC0000005'
                    StackTrace = '(?i)^Stacktrace|^- Native stacktrace|Obtained \d+ stack frames'
                    Codec = '(?i)vp8|video decoder|libvpx|Media Foundation|AVPro'
                    DXGI = '(?i)DXGI|GfxDevice|D3D11|Vulkan'
                    Allocator = '(?i)Could not allocate|Allocation failed|VirtualAlloc'
                    MonoFailure = '(?i)mono.*fatal|Unhandled Exception|StackOverflowException'
                    Shutdown = '(?i)Shutting down|Cleanup mono|Application.Quit'
                }
                $tailFlags = @($signaturePatterns.Keys | Where-Object { @($tail | Select-String -Pattern $signaturePatterns[$_]).Count })
                $nativeFrames = @(foreach ($line in $tail) {
                    foreach ($match in [regex]::Matches($line, '(?i)\b(?:UnityPlayer|mono-2\.0-bdwgc|ntdll|d3d11|dxgi|AVProVideo|nvwgf2umx|atidxx64)\.dll\b')) {
                        $match.Value.ToLowerInvariant()
                    }
                })
                $categories[$name] = [ordered]@{
                    Classified = $tailFlags; NativeModules = @($nativeFrames | Select-Object -Unique)

                    Utc = $modified.ToString('O')
                    Crash = @($tail | Where-Object { $_ -match '(?i)crash|access violation|fatal error' }).Count
                    OutOfMemory = @($tail | Where-Object { $_ -match '(?i)out of memory|Could not allocate|E_OUTOFMEMORY' }).Count
                    DeviceLost = @($tail | Where-Object { $_ -match '(?i)DEVICE_REMOVED|DEVICE_HUNG|device lost' }).Count
                    Quit = @($tail | Where-Object { $_ -match '(?i)OnApplicationQuit|Application.Quit|Shutting down' }).Count
                }
            }
        }
    }
    [void][IO.Directory]::CreateDirectory($OutputDirectory)
    $diagnostic = [ordered]@{ Run = 47148212047; Events = $events; Player = $categories }
    $diagnostic | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'scene-preflight.json') -Encoding UTF8
    Write-Output ($diagnostic | ConvertTo-Json -Depth 6 -Compress)
    return
}

$installation = Find-DDInstallation
$output = [IO.Path]::GetFullPath($OutputDirectory)
if (Test-Path -LiteralPath $output) { throw 'scene-output-exists' }
$gamePrefix = $installation.Root.TrimEnd('\','/') + [IO.Path]::DirectorySeparatorChar
if ($output -eq $installation.Root -or $output.StartsWith($gamePrefix,[StringComparison]::OrdinalIgnoreCase)) { throw 'scene-output-in-game' }
Assert-DDDirectoryTree (Split-Path -Parent $output)
[void][IO.Directory]::CreateDirectory($output)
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
