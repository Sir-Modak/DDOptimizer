[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../scripts/Deployment.ps1')

# Narrow read-only check for the current-profile transaction. Never launches
# Steam or the editor, reads campaign contents, backs up preferences, or writes
# to the game/profile. Existing SaveFile_* directories are not ours.
function Read-LocalTarget([string]$Path) {
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { return 'reparse' }
        if ($item.PSIsContainer) { return 'directory' }
        return 'file'
    } catch [System.Management.Automation.ItemNotFoundException] { return 'absent' }
    catch { return 'unreadable' }
}
function Assert-PlainAncestors([string]$Path) {
    $dir = [IO.DirectoryInfo]::new([IO.Path]::GetFullPath($Path))
    while ($dir) {
        $state = Read-LocalTarget $dir.FullName
        if ($state -notin @('directory','absent')) { throw 'unverified-path-ancestor' }
        $dir = $dir.Parent
    }
}
$report = [ordered]@{
    Schema = 1; Status = 'blocked'; Stage = 'installation'; Reason = $null
    EditorLaunched = $false; InstallationModified = $false; ProfileModified = $false
    Recovery = $null; Preferences = $null; PassiveLoader = $null
    TransactionAuthorized = $false
}
$blockers = [Collections.Generic.List[string]]::new()
try {
    $installation = Find-DDInstallation
    $report.GameSHA256 = $installation.GameHash
    $processes = @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue)
    try { $report.EditorProcessCount = $processes.Count }
    finally { foreach ($p in $processes) { $p.Dispose() } }
    if ($report.EditorProcessCount -ne 0) { $blockers.Add('editor-active') }
    $report.Stage = 'native-recovery-targets'
    $metadata = [IO.File]::ReadAllLines((Get-DDSafePath $installation.Root 'Dynamic Dungeons Editor_Data/app.info'))
    if ($metadata.Length -lt 2 -or @($metadata[0..1] | Where-Object { $_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$' }).Count) {
        throw 'unity-profile-identity-unverified'
    }
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    if (-not [IO.Path]::IsPathRooted($local)) { throw 'local-appdata-unverified' }
    $data = Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
    Assert-PlainAncestors $data
    $dataState = Read-LocalTarget $data
    $recovery = [ordered]@{ Root = $dataState; PrefixDirectories = 0; WithoutLock = 0; WithLock = 0; Unverified = 0 }
    if ($dataState -eq 'directory') {
        # SaveFile2.IsThereUnsavedOnDisk enumerates immediate subdirectories;
        # exact case-sensitive StartsWith("SaveFile_") in pinned native IL.
        foreach ($d in [IO.DirectoryInfo]::new($data).EnumerateDirectories()) {
            if (-not $d.Name.StartsWith('SaveFile_',[StringComparison]::Ordinal)) { continue }
            $recovery.PrefixDirectories++
            if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { $recovery.Unverified++; continue }
            switch (Read-LocalTarget (Join-Path $d.FullName '.lock')) {
                'file' { $recovery.WithLock++ }
                'absent' { $recovery.WithoutLock++ }
                default { $recovery.Unverified++ }
            }
        }
    } elseif ($dataState -ne 'absent') { $blockers.Add('persistent-root-unverified') }
    $report.Recovery = $recovery
    if ($recovery.PrefixDirectories -gt 0) { $blockers.Add('existing-native-recovery-directories') }
    $report.Stage = 'exact-preference-targets'
    # No registry values are read or exported; only count value-name classes.
    # This cannot certify which serialized UI components will write on launch.
    $prefsPath = 'Software\' + $metadata[0] + '\' + $metadata[1]
    $pref = [ordered]@{ FileBasedPrefs = Read-LocalTarget (Join-Path $data 'playerPrefs.txt')
        Registry = 'absent'; ValueCount = 0; SubkeyCount = 0; RecentFiles = 0
        FixedWarningOrDlc = 0; DynamicUiNames = 0; OtherNames = 0
        ExactStartupWriteSetCertified = $false }
    $reg = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($prefsPath,$false)
    if ($reg) {
        try {
            $pref.Registry = 'present'
            $pref.SubkeyCount = $reg.SubKeyCount
            $names = $reg.GetValueNames()
            $pref.ValueCount = $names.Length
            foreach ($name in $names) {
                # Only classify known logical names/known UI suffixes, never
                # publish any names, values, absolute paths or user identifiers.
                $logical = $name -creplace '_h[0-9]+$',''
                if ($logical -ceq 'recentFiles') { $pref.RecentFiles++ }
                elseif ($logical -cin @('hardwareWarningShown','hardwareWarningShownAddFile','dlcshow','DD.InitiativeTracker.DisplayPositionV2')) {
                    $pref.FixedWarningOrDlc++
                } elseif ($logical -cmatch '(?:HSelectorValue|Switch|Dropdown|Toggle[0-9]+|Radial|MUIPSliderValue)$') {
                    $pref.DynamicUiNames++
                } else { $pref.OtherNames++ }
            }
        } finally { $reg.Dispose() }
    }
    $report.Preferences = $pref
    if ($pref.FileBasedPrefs -notin @('file','absent')) { $blockers.Add('file-based-preferences-unverified') }
    # Logical keys are not a physical registry write-set. Missing keys can be
    # created by startup; native Unity writes are not in Assembly-CSharp IL.
    $blockers.Add('startup-registry-write-set-unverified')
    $report.Stage = 'passive-loader-targets'
    $passive = [ordered]@{ Loader = Get-DDLoaderState $installation.Root
        OtherExtensions = Test-DDOtherExtensions $installation.Root
        Journal = Read-LocalTarget (Get-DDSafePath $installation.Root $script:DDJournal)
        Adapter = Read-LocalTarget (Get-DDSafePath $installation.Root 'BepInEx/plugins/DDScenario.dll')
        LogOutput = Read-LocalTarget (Get-DDSafePath $installation.Root 'BepInEx/LogOutput.log')
        LoaderConfig = Read-LocalTarget (Get-DDSafePath $installation.Root 'BepInEx/config/BepInEx.cfg')
        Cache = Read-LocalTarget (Get-DDSafePath $installation.Root 'BepInEx/cache') }
    $report.PassiveLoader = $passive
    if ($passive.Loader -notin @('Absent','Pinned') -or $passive.OtherExtensions -or $passive.Journal -ne 'absent' -or $passive.Adapter -ne 'absent') {
        $blockers.Add('installation-ownership-unverified')
    }
    if ($passive.Cache -notin @('absent','directory') -or $passive.LogOutput -notin @('absent','file') -or $passive.LoaderConfig -notin @('absent','file')) {
        $blockers.Add('passive-loader-target-unverified')
    }
    $report.Stage = 'complete'
    $report.Reason = 'no-certified-local-transaction'
} catch {
    $report.Reason = if ($_.Exception.Message -cmatch '^[a-z-]{3,80}$') { $_.Exception.Message } else { $_.Exception.GetType().Name }
    $blockers.Add('preflight-incomplete')
}
$report.Blockers = $blockers.ToArray()
if (Test-Path -LiteralPath $OutputDirectory) { throw 'research-local-output-exists' }
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$json = ConvertTo-Json -InputObject $report -Depth 6
[IO.File]::WriteAllText((Join-Path $OutputDirectory 'scene-preflight.json'),$json,[Text.UTF8Encoding]::new($false))
Write-Output ('Local import gate: ' + ($report.Blockers -join ',') + '; stage: ' + $report.Stage)
