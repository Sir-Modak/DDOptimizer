[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../scripts/Deployment.ps1')

# Read only: no editor/Steam launch, no install, no profile/registry writes.
# No user names, SIDs, absolute paths, registry values or media in the report.
function Get-ImportPathState([string]$Path) {
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($item.PSProvider.Name -eq 'FileSystem' -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return 'reparse' }
        return 'present'
    } catch [System.Management.Automation.ItemNotFoundException] {
        return 'absent'
    } catch {
        return 'unreadable'
    }
}
function Get-ImportDirectoryChainState([string]$Path) {
    $missing = $false
    $current = [IO.Path]::GetFullPath($Path)
    while ($current) {
        $state = Get-ImportPathState $current
        if ($state -in @('reparse','unreadable')) { return $state }
        if ($state -eq 'absent') { $missing = $true }
        elseif (-not (Get-Item -LiteralPath $current -Force -ErrorAction Stop).PSIsContainer) { return 'not-directory' }
        $parent = [IO.Path]::GetDirectoryName($current)
        if ($parent -eq $current) { break }
        $current = $parent
    }
    if ($missing) { 'absent' } else { 'present' }
}

$report = [ordered]@{ Schema = 1; Status = 'blocked'; Stage = 'profile'; Reason = $null
    EditorLaunched = $false; InstallationModified = $false; ProfileModified = $false }
$blockers = [Collections.Generic.List[string]]::new()
$work = $null
try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        $report.Interactive = [Environment]::UserInteractive
        $report.NonElevated = -not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        $report.IsolatedSID = if (-not $env:DDOPTIMIZER_ISOLATED_SID) { 'missing' }
            elseif ($env:DDOPTIMIZER_ISOLATED_SID -ceq $identity.User.Value) { 'matched' } else { 'mismatch' }
    } finally { $identity.Dispose() }
    if (-not $report.Interactive) { $blockers.Add('noninteractive-session') }
    if (-not $report.NonElevated) { $blockers.Add('elevated-session') }
    if ($report.IsolatedSID -ne 'matched') { $blockers.Add('isolated-sid-' + $report.IsolatedSID) }
    $report.Stage = 'installation'
    $installation = Find-DDInstallation
    $report.GameSHA256 = $installation.GameHash
    $metadata = [IO.File]::ReadAllLines((Get-DDSafePath $installation.Root 'Dynamic Dungeons Editor_Data/app.info'))
    if ($metadata.Length -lt 2 -or @($metadata[0..1] | Where-Object { $_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$' }).Count) {
        throw 'unity-profile-identity-unverified'
    }
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    if (-not [IO.Path]::IsPathRooted($local)) { throw 'local-appdata-unverified' }
    $data = Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
    $prefs = 'HKCU:/Software/' + $metadata[0] + '/' + $metadata[1]
    $chain = Get-ImportDirectoryChainState (Split-Path -Parent $data)
    $report.UnityProfile = Get-ImportPathState $data
    $report.UnityProfileParent = $chain
    $report.PlayerPrefs = Get-ImportPathState $prefs
    if ($chain -notin @('absent','present')) { $blockers.Add('unity-profile-parent-' + $chain) }
    if ($report.UnityProfile -ne 'absent') { $blockers.Add('unity-profile-' + $report.UnityProfile) }
    if ($report.PlayerPrefs -ne 'absent') { $blockers.Add('player-prefs-' + $report.PlayerPrefs) }
    $processes = @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue)
    try { $report.EditorProcessCount = $processes.Count } finally { foreach ($p in $processes) { $p.Dispose() } }
    $report.Loader = Get-DDLoaderState $installation.Root
    $report.BepInEx = Get-ImportPathState (Get-DDSafePath $installation.Root 'BepInEx')
    if ($report.EditorProcessCount) { $blockers.Add('editor-active') }
    if ($report.Loader -ne 'Absent' -or $report.BepInEx -ne 'absent') { $blockers.Add('installation-not-isolated') }
    if (Test-DDOtherExtensions $installation.Root) { $blockers.Add('other-extensions') }
    foreach ($rel in @($script:DDPlugin,$script:DDJournal,'BepInEx/plugins/DDScenario.dll','DDOptimizer-install.json','DDOptimizer-0.2.lock')) {
        if ((Get-ImportPathState (Get-DDSafePath $installation.Root $rel)) -ne 'absent') {
            if (-not $blockers.Contains('installation-residue')) { $blockers.Add('installation-residue') }
        }
    }

    $report.Stage = 'native-storage'
    # Existing verified Cecil path, not reflection-loading or executing game code.
    $work = New-DDWorkDirectory
    $loader = Expand-DDLoader $work
    [void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Join-Path $loader 'BepInEx/core/Mono.Cecil.dll')))
    $assembly = [Mono.Cecil.AssemblyDefinition]::ReadAssembly($installation.Assembly)
    try {
        $methods = @(foreach ($type in $assembly.MainModule.GetTypes()) {
            foreach ($m in $type.Methods) {
                if (-not $m.HasBody) { continue }
                $calls = @($m.Body.Instructions | Where-Object { $_.Operand -is [Mono.Cecil.MethodReference] })
                # All direct filesystem/profile root and mutation sinks in the original game.
                $sinks = @($calls | Where-Object { $_.Operand.FullName -match 'System.IO.(?:File|Directory|FileStream|StreamWriter|FileInfo|DirectoryInfo|FileSystemInfo|Path)::|UnityEngine.Application::get_(?:persistentDataPath|dataPath|temporaryCachePath|streamingAssetsPath)|System.Environment::GetFolderPath|UnityEngine.PlayerPrefs::|Microsoft.Win32.Registry|DDPlayerPrefs' })
                $scope = $type.FullName -match '^DynamicDungeons\.(?:FileHandling|SaveLoadSystem|Campaigns|MainMenu\.CampaignLoader|UI\.FileBasedPlayerPrefs)(?:[./]|$)'
                $entry = $scope -and $m.Name -match 'SelectLoading|OnBeginDrag|OnDrag|OnEndDrag|CreateSaveFile|SaveStoryData|OpenSaveFile|CloseSaveFile|OnQuit|Register|Library|PreviouslyOpenedFolder'
                if (-not $sinks.Count -and -not $entry) { continue }
                $flow = @(if ($scope -or $sinks.Count) {
                    foreach ($i in ($m.Body.Instructions | Select-Object -First 1500)) {
                        $op = $i.Operand
                        $safe = if ($op -is [Mono.Cecil.MethodReference] -or $op -is [Mono.Cecil.FieldReference] -or $op -is [Mono.Cecil.TypeReference]) { [string]$op.FullName }
                            elseif ($op -is [Mono.Cecil.Cil.Instruction]) { 'IL_{0:X4}' -f $op.Offset }
                            elseif ($op -is [Mono.Cecil.Cil.Instruction[]]) { @($op | ForEach-Object { 'IL_{0:X4}' -f $_.Offset }) }
                            elseif ($op -is [Mono.Cecil.Cil.VariableDefinition] -or $op -is [Mono.Cecil.ParameterDefinition]) { [string]$op.Index }
                            elseif ($op -is [string]) {
                                # Only simple, non-absolute constants from the pinned game binary.
                                if ($op -cmatch '^[A-Za-z0-9_. -]{1,80}$' -and $op -notmatch '^\.\.?$') { $op } else { '[literal-redacted]' }
                            }
                            elseif ($op -is [ValueType]) { [string]$op }
                            else { $null }
                        [ordered]@{ At = $i.Offset; Op = $i.OpCode.Name; Operand = $safe }
                    }
                })
                [ordered]@{ Method = $m.FullName; Sinks = @($sinks | ForEach-Object { [string]$_.Operand.FullName } | Select-Object -Unique)
                    Calls = @($calls | ForEach-Object { [string]$_.Operand.FullName } | Select-Object -Unique)
                    FlowComplete = ($flow.Count -eq $m.Body.Instructions.Count); Flow = $flow }
            }
        })
        $report.Native = [ordered]@{ Status = 'review-required'; Methods = $methods; MethodCount = $methods.Count
            IncompleteFlow = @($methods | Where-Object { -not $_.FlowComplete }).Count }
    } finally { $assembly.Dispose() }
    if ((Get-DDHash $installation.Assembly) -cne $installation.GameHash) { throw 'assembly-changed' }
    $blockers.Add('native-write-roots-not-certified')
    $report.Stage = 'complete'
    $report.Reason = 'preflight-only-no-write-authorization'
} catch {
    $report.Reason = if ($_.Exception.Message -cmatch '^[a-z-]{3,80}$') { $_.Exception.Message } else { $_.Exception.GetType().Name }
    $blockers.Add('preflight-incomplete')
} finally {
    if ($work) { Remove-Item -LiteralPath $work -Recurse -Force }
}
$report.Blockers = $blockers.ToArray()
if (Test-Path -LiteralPath $OutputDirectory) { throw 'research-import-output-exists' }
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$json = ConvertTo-Json -InputObject $report -Depth 12 -Compress
if ([Text.Encoding]::UTF8.GetByteCount($json) -gt 8388608) { throw 'research-import-report-limit' }
[IO.File]::WriteAllText((Join-Path $OutputDirectory 'scene-preflight.json'), $json, [Text.UTF8Encoding]::new($false))
Write-Output ('P2 import preflight: ' + ($report.Blockers -join ',') + '; stage: ' + $report.Stage + '; reason: ' + $report.Reason)
Write-Output ('Native storage methods: ' + $report.Native.MethodCount)
