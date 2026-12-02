[CmdletBinding()]
param(
    [string]$GameRoot,
    [string]$BepInExZip,
    [string]$Output = (Join-Path $PSScriptRoot '../../artifacts/assembly-map.json')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../scripts/Common.ps1')
. (Join-Path $PSScriptRoot 'MethodBody.ps1')
$installation = Find-DDInstallation $GameRoot -AllowUnsupported
$work = New-DDWorkDirectory
try {
    $loader = Expand-DDLoader $work $BepInExZip
    # Cecil reads metadata and IL bytes. No game assembly is loaded into PowerShell or copied.
    [void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Join-Path $loader 'BepInEx/core/Mono.Cecil.dll')))
    $assembly = [Mono.Cecil.AssemblyDefinition]::ReadAssembly($installation.Assembly)
    try {
        $targets = [ordered]@{
            VideoPreview = 'LoadedVideoUrl|VideoPlayer|VideoTexture|VideoPreview'
            StaticTexture = 'LoadedImage|ImageLibrary|StaticTexture|Texture2D|LoadImage'
            AssetLibrary = 'FileHandling|AssetLibrary|Thumbnail|ScrollRect|Virtualiz'
            AVPro = 'AVPro|RenderHeads|MediaPlayer|VideoRender'
        }
        $allTypes = $assembly.MainModule.GetTypes()
        $inventory = [ordered]@{}
        foreach ($group in $targets.Keys) {
            $pattern = $targets[$group]
            $inventory[$group] = @(foreach ($type in $allTypes) {
                foreach ($method in $type.Methods) {
                    if (-not $method.HasBody) { continue }
                    $calls = @($(foreach ($instruction in $method.Body.Instructions) {
                        if ($instruction.Operand -is [Mono.Cecil.MethodReference] -and
                            $instruction.OpCode.FlowControl -eq [Mono.Cecil.Cil.FlowControl]::Call) {
                            $reference = $instruction.Operand
                            if ($reference.DeclaringType.FullName -match $pattern -or $reference.Name -match $pattern -or
                                $type.FullName -match 'LoadedVideoUrl$') {
                                $reference.DeclaringType.FullName + '::' + $reference.Name
                            }
                        }
                    }) | Sort-Object -Unique)
                    if ($type.FullName -notmatch $pattern -and $method.Name -notmatch $pattern -and -not $calls.Count) { continue }
                    [ordered]@{
                        Type = $type.FullName; Method = $method.Name; ReturnType = $method.ReturnType.FullName
                        Parameters = @($method.Parameters | ForEach-Object { $_.ParameterType.FullName })
                        DirectCalls = $calls; ILBytes = $method.Body.CodeSize
                        ExceptionHandlers = $method.Body.ExceptionHandlers.Count
                    }
                }
            })
        }
        $approvedCandidate = 'unavailable'
        $module = $assembly.MainModule
        $frameType = $module.GetType('DynamicDungeons.FileHandling.LoadedFiles.LoadedVideoUrl')
        if ($frameType) {
            $frame = @($frameType.Methods | Where-Object {
                $_.Name -eq 'ProcessFrame' -and $_.HasBody -and -not $_.IsStatic -and $_.ReturnType.FullName -eq 'System.Void' -and
                ($_.Parameters.ParameterType.FullName -join ',') -eq 'UnityEngine.Video.VideoPlayer,System.Int64'
            })
            if ($frame.Count -eq 1) {
                $approvedCandidate = Get-DDMethodBodyHash $installation.Assembly $frame[0].RVA $frame[0].Body.CodeSize
            }
        }
        if ((Get-DDHash $installation.Assembly) -ne $installation.GameHash) { throw 'Assembly changed during analysis.' }
        $report = [ordered]@{
            Schema = 2; SteamBuildId = $installation.BuildId; GameSHA256 = $installation.GameHash
            AssemblyReferences = @($module.AssemblyReferences | ForEach-Object { @{ Name = $_.Name; Version = $_.Version.ToString() } })
            ProcessFrameILSHA256 = $approvedCandidate; Candidates = $inventory
        }
        $directory = Split-Path -Parent ([IO.Path]::GetFullPath($Output))
        [IO.Directory]::CreateDirectory($directory) | Out-Null
        $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Output -Encoding UTF8
        Write-Host 'Local assembly map written. The hash identifies the candidate and does not approve it.'
    } finally { $assembly.Dispose() }
} finally { Remove-Item -LiteralPath $work -Recurse -Force }
