# P2 external import: fail closed before installation or Steam launch.
# The pinned native flow was reviewed in run 47428153811 (profile/registry,
# SaveFile2.TempFolderPath, AddFileToZip, FileBasedPrefs and native drag).
$script:DDImportGameHash = 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A'
$script:DDImportMedia = @{ png = 'D79315AB6BCFB59ADA997865C6DEC74DEEE5C5A8BAB4ECD24B92ADC290D39344'
    webm = '5F544A4F4A8BA1CD349B652003C7DD4BC85FF12287BAF67AD67F5BF5F2CEE0EF' }
function Get-DDImportPathState([string]$Path) {
    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if ($item.PSProvider.Name -eq 'FileSystem' -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return 'reparse' }
        'present'
    } catch [System.Management.Automation.ItemNotFoundException] { 'absent' }
    catch { 'unreadable' }
}
function Get-DDImportChainState([string]$Path) {
    $missing = $false
    $current = [IO.Path]::GetFullPath($Path)
    while ($current) {
        $state = Get-DDImportPathState $current
        if ($state -in @('reparse','unreadable')) { return $state }
        if ($state -eq 'absent') { $missing = $true }
        elseif (-not (Get-Item -LiteralPath $current -Force -ErrorAction Stop).PSIsContainer) { return 'not-directory' }
        $parent = [IO.Path]::GetDirectoryName($current)
        if ($parent -eq $current) { break }
        $current = $parent
    }
    if ($missing) { 'absent' } else { 'present' }
}
function Get-DDImportIssues($State) {
    @(
        if ($State.SID -cne 'matched') { 'isolated-sid-' + $State.SID }
        if ($State.Interactive -ne $true -or $State.NonElevated -ne $true) { 'session-not-isolated' }
        if ($State.GameSHA256 -cne $script:DDImportGameHash) { 'native-binding-unverified' }
        if ($State.Data -cne 'absent') { 'unity-profile-' + $State.Data }
        if ($State.Prefs -cne 'absent') { 'player-prefs-' + $State.Prefs }
        if ($State.Cache -cne 'absent') { 'unity-cache-' + $State.Cache }
        if ($State.CacheApproved -ne $true) { 'cache-root-not-provisioned' }
        if ($State.InstallationClean -ne $true) { 'installation-not-isolated' }
        if ($State.EditorClosed -ne $true) { 'editor-active-or-unreadable' }
    )
}
function Get-DDImportGate($Installation) {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        $sid = if (-not $env:DDOPTIMIZER_ISOLATED_SID) { 'missing' } elseif ($env:DDOPTIMIZER_ISOLATED_SID -ceq $identity.User.Value) { 'matched' } else { 'mismatch' }
        $nonElevated = -not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } finally { $identity.Dispose() }
    $metadata = [IO.File]::ReadAllLines((Get-DDSafePath $Installation.Root 'Dynamic Dungeons Editor_Data/app.info'))
    if ($metadata.Length -lt 2 -or @($metadata[0..1] | Where-Object { $_ -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,80}$' -or $_ -match '[ .]$' }).Count) { throw 'external-profile-identity' }
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    if (-not [IO.Path]::IsPathRooted($local)) { throw 'external-profile-root' }
    $data = Join-Path (Join-Path (Join-Path (Split-Path -Parent $local) 'LocalLow') $metadata[0]) $metadata[1]
    $prefs = 'HKCU:/Software/' + $metadata[0] + '/' + $metadata[1]
    # The cache location must be explicitly provisioned for this isolated account.
    # No arbitrary paths, whole Temp, profile roots, reparse points or existing data.
    $cache = $null; $approved = $false; $inside = $false
    if ($env:DDOPTIMIZER_ISOLATED_CACHE -and [IO.Path]::IsPathRooted($env:DDOPTIMIZER_ISOLATED_CACHE)) {
        $cache = [IO.Path]::GetFullPath($env:DDOPTIMIZER_ISOLATED_CACHE).TrimEnd('\','/')
        $data = [IO.Path]::GetFullPath($data).TrimEnd('\','/')
        $inside = $cache -ieq $data -or $cache.StartsWith($data + '\',[StringComparison]::OrdinalIgnoreCase)
        $tempProduct = Join-Path (Join-Path (Join-Path $local 'Temp') $metadata[0]) $metadata[1]
        $approved = $inside -or $cache -ieq $tempProduct
    }
    $clean = (Get-DDLoaderState $Installation.Root) -eq 'Absent' -and (Get-DDImportPathState (Get-DDSafePath $Installation.Root 'BepInEx')) -eq 'absent' -and
        -not (Test-DDOtherExtensions $Installation.Root)
    foreach ($rel in @($script:DDPlugin,$script:DDJournal,'DDOptimizer-install.json','DDOptimizer-0.2.lock')) {
        if ((Get-DDImportPathState (Get-DDSafePath $Installation.Root $rel)) -ne 'absent') { $clean = $false }
    }
    $state = [ordered]@{ SID = $sid; Interactive = [Environment]::UserInteractive; NonElevated = $nonElevated
        GameSHA256 = $Installation.GameHash; Data = Get-DDImportChainState $data; Prefs = Get-DDImportPathState $prefs
        Cache = $(if ($approved) { Get-DDImportChainState $cache } else { 'unverified' }); CacheApproved = $approved
        InstallationClean = $clean; EditorClosed = @(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count -eq 0 }
    $state.Issues = @(Get-DDImportIssues $state)
    [pscustomobject]@{ Data = $data; Prefs = $prefs; Cache = $cache; CacheInsideData = $inside; Report = $state }
}
function Assert-DDImportCleanupRoot($Gate) {
    if ($null -eq $Gate -or $Gate.Report.Issues.Count -ne 0) { throw 'external-cleanup-not-owned' }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        if ($env:DDOPTIMIZER_ISOLATED_SID -cne $identity.User.Value) { throw 'external-cleanup-sid-changed' }
    } finally { $identity.Dispose() }
    if (@(Get-Process -Name $script:DDEditor -ErrorAction SilentlyContinue).Count) { throw 'external-cleanup-editor-active' }
    foreach ($path in @($Gate.Data,$Gate.Cache)) {
        if ((Get-DDImportChainState $path) -notin @('absent','present')) { throw 'external-cleanup-path-unverified' }
    }
    if ((Get-DDImportPathState $Gate.Prefs) -notin @('absent','present')) { throw 'external-cleanup-registry-unverified' }
}
function Assert-DDImportFresh($Gate) {
    Assert-DDImportCleanupRoot $Gate
    if ((Get-DDImportChainState $Gate.Data) -ne 'absent' -or (Get-DDImportChainState $Gate.Cache) -ne 'absent' -or
        (Get-DDImportPathState $Gate.Prefs) -ne 'absent') { throw 'external-profile-not-fresh' }
}
function Get-DDExternalImportSignalNames {
    @('import-roots-verified','import-native-png','import-native-webm','import-saved','import-ready','display','settings',
        'import-focus-initial','import-focus-final') + @(foreach ($stage in @('initial','reopened')) {
        "import-render-$stage"; "import-grid-$stage"; "import-grid-config-$stage"; "import-playback-$stage"
        foreach ($id in @('png','webm')) { "import-geometry-$id-$stage"; "import-alpha-$id-$stage" }
    })
}
function Convert-DDImportNumbers([string]$Value,[int]$Count) {
    if ($Value -cnotmatch '^-?\d+(?:\.\d+)?(?: -?\d+(?:\.\d+)?)*$') { return }
    $parts = $Value.Split(' ')
    if ($parts.Length -ne $Count) { return }
    foreach ($part in $parts) {
        $n = 0.0
        if (-not [double]::TryParse($part,[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$n) -or
            [double]::IsNaN($n) -or [double]::IsInfinity($n)) { return }
        $n
    }
}
function Get-DDExternalArmIssues($Arm) {
    $issues = [Collections.Generic.List[string]]::new()
    foreach ($name in (Get-DDExternalImportSignalNames)) {
        if (-not $Arm.Signals[$name]) { $issues.Add('missing-' + $name) }
    }
    if ($Arm.Signals['import-roots-verified'] -cne '1') { $issues.Add('ownership-unverified') }
    if ($Arm.Signals['import-native-png'] -cne $script:DDImportMedia.png -or $Arm.Signals['import-native-webm'] -cne $script:DDImportMedia.webm) { $issues.Add('native-import-identity') }
    if ($Arm.Signals['display'] -cnotmatch '^[1-9]\d* [1-9]\d* [1-9]\d*$' -or $Arm.Signals['settings'] -cnotmatch '^\d+ -?\d+$') { $issues.Add('display-or-settings') }
    foreach ($stage in @('initial','reopened')) {
        if ($Arm.Signals["import-render-$stage"] -cne '3') { $issues.Add('render-' + $stage) }
        if ($Arm.Signals["import-playback-$stage"] -cne '1') { $issues.Add('playback-' + $stage) }
        $grid = @(Convert-DDImportNumbers $Arm.Signals["import-grid-$stage"] 3)
        if ($grid.Count -ne 3 -or $grid[0] -lt .001 -or $grid[0] -gt .30 -or $grid[1] -lt 3 -or $grid[2] -lt 3) { $issues.Add('grid-' + $stage) }
        foreach ($id in @('png','webm')) {
            $alpha = @(Convert-DDImportNumbers $Arm.Signals["import-alpha-$id-$stage"] 5)
            $target = @(.05,.25,.50,.75,.95)
            if ($alpha.Count -ne 5 -or @(for ($i=0;$i -lt 5;$i++) { if ([math]::Abs($alpha[$i]-$target[$i]) -gt .15) { $i } }).Count) { $issues.Add("alpha-$id-$stage") }
            $g = @(Convert-DDImportNumbers $Arm.Signals["import-geometry-$id-$stage"] 11)
            $dims = if ($id -eq 'png') { @(512,512) } else { @(640,360) }
            if ($g.Count -ne 11 -or $g[1] -ne $dims[0] -or $g[2] -ne $dims[1] -or $g[5] -le 0 -or $g[6] -le 0 -or
                $g[7] -lt .03 -or $g[8] -lt .03 -or $g[9] -gt .97 -or $g[10] -gt .97 -or $g[9]-$g[7] -lt .10 -or $g[10]-$g[8] -lt .10) { $issues.Add("geometry-$id-$stage") }
        }
    }
    $gridInitial = @(Convert-DDImportNumbers $Arm.Signals["import-grid-config-initial"] 3)
    $gridReopen = @(Convert-DDImportNumbers $Arm.Signals["import-grid-config-reopened"] 3)
    if ($gridInitial.Count -ne 3 -or $gridReopen.Count -ne 3 -or $gridInitial[0] -le 0 -or $gridReopen[0] -le 0 -or $Arm.Signals["import-grid-config-initial"] -cne $Arm.Signals["import-grid-config-reopened"]) { $issues.Add("grid-config-reopen") }
    foreach ($id in @('png','webm')) {
        $a = @(Convert-DDImportNumbers $Arm.Signals["import-geometry-$id-initial"] 11)
        $b = @(Convert-DDImportNumbers $Arm.Signals["import-geometry-$id-reopened"] 11)
        if ($a.Count -ne 11 -or $b.Count -ne 11 -or $a[0] -ne $b[0] -or @(for($i=3;$i -lt 11;$i++){if([math]::Abs($a[$i]-$b[$i]) -gt $(if($i -lt 7){.03}else{.02})){$i}}).Count) { $issues.Add("reopened-geometry-$id") }
    }
    $issues.ToArray()
}
function Compare-DDExternalImport($A,$B) {
    if ($null -eq $A -or $null -eq $B) { return [pscustomobject]@{ Passed = $false; Issues = @('pair-incomplete'); Focus = $null } }
    $issues = [Collections.Generic.List[string]]::new()
    foreach ($arm in @($A,$B)) {
        if ($null -eq $arm -or $arm.Status -cne 'valid') { $issues.Add('arm-invalid'); continue }
        foreach ($issue in @(Get-DDExternalArmIssues $arm)) { $issues.Add($issue) }
    }
    if ($A.Signals['display'] -cne $B.Signals['display'] -or $A.Signals['settings'] -cne $B.Signals['settings']) { $issues.Add('display-settings-mismatch') }
    foreach ($stage in @('initial','reopened')) {
        if ($A.Signals["import-grid-config-$stage"] -cne $B.Signals["import-grid-config-$stage"]) { $issues.Add("grid-config-pair-$stage") }
        $aGrid = @(Convert-DDImportNumbers $A.Signals["import-grid-$stage"] 3)
        $bGrid = @(Convert-DDImportNumbers $B.Signals["import-grid-$stage"] 3)
        if ($aGrid.Count -ne 3 -or $bGrid.Count -ne 3 -or [math]::Abs($aGrid[0]-$bGrid[0]) -gt .02 -or
            [math]::Abs($aGrid[1]-$bGrid[1]) -gt 1 -or [math]::Abs($aGrid[2]-$bGrid[2]) -gt 1) { $issues.Add("grid-pair-$stage") }
        foreach ($id in @('png','webm')) {
            $valuesA = @(Convert-DDImportNumbers $A.Signals["import-geometry-$id-$stage"] 11)
            $valuesB = @(Convert-DDImportNumbers $B.Signals["import-geometry-$id-$stage"] 11)
            if ($valuesA.Count -ne 11 -or $valuesB.Count -ne 11 -or @(for($i=3;$i -lt 11;$i++){if([math]::Abs($valuesA[$i]-$valuesB[$i]) -gt $(if($i -lt 7){.03}else{.02})){$i}}).Count) { $issues.Add("geometry-pair-$id-$stage") }
            $valuesA = @(Convert-DDImportNumbers $A.Signals["import-alpha-$id-$stage"] 5)
            $valuesB = @(Convert-DDImportNumbers $B.Signals["import-alpha-$id-$stage"] 5)
            if ($valuesA.Count -ne 5 -or $valuesB.Count -ne 5 -or @(for($i=0;$i -lt 5;$i++){if([math]::Abs($valuesA[$i]-$valuesB[$i]) -gt .08){$i}}).Count) { $issues.Add("alpha-pair-$id-$stage") }
        }
    }
    [pscustomobject]@{ Passed = $issues.Count -eq 0; Issues = $issues.ToArray()
        Focus = [ordered]@{ A1 = @($A.Signals['import-focus-initial'],$A.Signals['import-focus-final']); B = @($B.Signals['import-focus-initial'],$B.Signals['import-focus-final']) } }
}
function Test-DDExternalImportCompletion($Comparison,$Execution) {
    $Comparison.Status -ceq 'external-import-passed' -and $Comparison.RollbackVerified -eq $true -and
    $Execution.Status -ceq 'external-import-passed' -and -not $Execution.FailureStage -and
    @($Execution.Steps | Where-Object { $_.Step -eq 'rollback' -and $_.Result -eq 'verified' }).Count -eq 1 -and
    @($Execution.Steps | Where-Object { $_.Step -in @('profile-A1','profile-B') -and $_.Result -eq 'verified' } | Select-Object -ExpandProperty Step -Unique).Count -eq 2
}
function Get-DDExternalImportEvidence([string]$Directory,[string]$Phase,[datetime]$After) {
    $signals = [ordered]@{}
    foreach ($name in ((Get-DDExternalImportSignalNames) + @('error','error-stack'))) {
        $path = Join-Path $Directory $name
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $v = [IO.File]::ReadAllText($path)
            if ($v -cmatch '^[A-Za-z0-9 ._:|+<>-]{1,1000}$') { $signals[$name] = $v }
        }
    }
    $issues = [Collections.Generic.List[string]]::new()
    $pidValue = 0; $valid = $false
    $pidPath = Join-Path $Directory 'pid'
    if ((Test-Path -LiteralPath $pidPath -PathType Leaf) -and [int]::TryParse([IO.File]::ReadAllText($pidPath),[ref]$pidValue)) {
        $process = Get-Process -Id $pidValue -ErrorAction SilentlyContinue
        if ($process) {
            try { $valid = $process.Path -eq $installation.Exe -and $process.SessionId -eq $session -and $process.StartTime.ToUniversalTime() -ge $After }
            finally { $process.Dispose() }
        }
    }
    if (-not $valid) { $issues.Add('editor-identity-unverified') }
    if ($signals.Contains('error')) { $issues.Add('native-scenario-error') }
    $log = Get-DDSafePath $installation.Root 'BepInEx/LogOutput.log'
    $markers = @()
    if ($valid -and (Test-Path -LiteralPath $log -PathType Leaf)) {
        $markers = @(Read-DDMarkers $log | Where-Object { $_.EditorPid -eq $pidValue -and $_.Utc -ge $After -and $_.GameSHA256 -ceq $installation.GameHash -and $_.PluginSHA256 -ceq $build.PluginSHA256 } | Sort-Object Utc)
    }
    $features = if ($markers.Count) { $markers[-1].Features }
    if (@($markers | Where-Object Kind -eq 'start').Count -ne 1 -or -not $features) { $issues.Add('native-feature-markers-unverified') }
    else {
        $expected = if ($Phase -eq 'B') { 'active' } else { 'disabled' }
        foreach ($name in @('CPUCopy','Decoder','Allocation','Lazy','Layout')) {
            if (@($markers | Where-Object { $_.Features.$name -ne $expected }).Count) { $issues.Add('feature-' + $name) }
        }
        if ($features.Imports.Pending -ne 0 -or $features.Imports.Started -ne ($features.Imports.Completed + $features.Imports.Failed)) { $issues.Add('native-pending') }
        if ($Phase -eq 'B' -and ($features.Pending -ne 0 -or $features.Waiting -ne 0 -or $features.Failed -ne 0 -or $features.RefreshCallbackFailures -ne 0)) { $issues.Add('optimized-pending-or-failure') }
    }
    $arm = [pscustomobject]@{ Phase = $Phase; Signals = $signals; Features = $features; Markers = $markers }
    foreach ($issue in @(Get-DDExternalArmIssues $arm)) { $issues.Add($issue) }
    $arm | Add-Member -NotePropertyName Status -NotePropertyValue $(if ($issues.Count) { 'invalid' } else { 'valid' })
    $arm | Add-Member -NotePropertyName Issues -NotePropertyValue $issues.ToArray()
    $arm
}
