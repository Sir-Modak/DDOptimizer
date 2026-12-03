. (Join-Path $PSScriptRoot 'Common.ps1')
$script:DDLoaderFiles = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'LoaderFiles.json') -Raw | ConvertFrom-Json

function Get-DDLoaderEntries {
    foreach ($entry in $script:DDLoaderFiles.PSObject.Properties) {
        [pscustomobject]@{ Relative = $entry.Name; SHA256 = $entry.Value }
    }
}

function Get-DDLoaderState([string]$Root) {
    $entries = @(Get-DDLoaderEntries)
    $core = Get-DDSafePath $Root 'BepInEx/core'
    if (Test-Path -LiteralPath $core -PathType Container) {
        $allowed = @($entries | ForEach-Object Relative)
        foreach ($dll in Get-ChildItem -LiteralPath $core -File -Filter '*.dll' -Force) {
            if (('BepInEx/core/' + $dll.Name) -notin $allowed) { return 'Conflict' }
        }
    }
    $found = 0
    foreach ($entry in $entries) {
        $path = Get-DDSafePath $Root $entry.Relative
        if (-not (Test-Path -LiteralPath $path)) { continue }
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-DDHash $path) -ne $entry.SHA256) {
            return 'Conflict'
        }
        $found++
    }
    if ($found -eq $entries.Count) { return 'Pinned' }
    if ($found -eq 0) { return 'Absent' }
    'Conflict'
}

function Test-DDOtherExtensions([string]$Root, [string]$ApprovedScenarioHash) {
    foreach ($relative in @('BepInEx/plugins', 'BepInEx/patchers')) {
        $directory = Get-DDSafePath $Root $relative
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) { continue }
        # A nonempty subdirectory may contain another mod, including behind a junction.
        foreach ($item in Get-ChildItem -LiteralPath $directory -Force) {
            if ($item.FullName -eq (Get-DDSafePath $Root $script:DDPlugin)) { continue }
            if ($ApprovedScenarioHash -cmatch '^[A-F0-9]{64}$' -and
                $item.FullName -eq (Get-DDSafePath $Root 'BepInEx/plugins/DDScenario.dll') -and
                -not $item.PSIsContainer -and (Get-DDHash $item.FullName) -ceq $ApprovedScenarioHash) { continue }
            return $true
        }
    }
    $false
}

function Read-DDJournal([string]$Root) {
    $path = Get-DDSafePath $Root $script:DDJournal
    $record = [IO.File]::ReadAllText($path) | ConvertFrom-Json
    if ($record.Version -ne '0.2.0' -or $record.PluginSHA256 -cnotmatch '^[A-F0-9]{64}$' -or
        $record.Stage -cnotmatch '^\.ddoptimizer-stage-[a-f0-9]{32}$' -or $record.OwnsLoader -isnot [bool]) {
        throw 'Invalid installation journal. No payload was removed.'
    }
    $record
}

function Undo-DDInstall([string]$Root) {
    $record = Read-DDJournal $Root
    $plugin = Get-DDSafePath $Root $script:DDPlugin
    $loaderEntries = @(Get-DDLoaderEntries)
    $entries = @()
    if ($record.OwnsLoader) { $entries += $loaderEntries }
    $entries += [pscustomobject]@{ Relative = $script:DDPlugin; SHA256 = $record.PluginSHA256 }
    $stage = Get-DDSafePath $Root $record.Stage
    $ready = Get-DDSafePath $Root ($record.Stage + '/ready')
    $paths = @(for ($i = 0; $i -lt $entries.Count; $i++) {
        Get-DDSafePath $Root ($record.Stage + '/' + $i + '.new')
    })
    $order = @(0..($entries.Count - 1) | Sort-Object -Property @{ Expression = {
        switch ($entries[$_].Relative) {
            $script:DDPlugin { 0 }
            'winhttp.dll' { 1 }
            default { 2 }
        }
    } })
    $keepLoader = $false
    if ($record.OwnsLoader) {
        $keepLoader = Test-DDOtherExtensions $Root
        foreach ($entry in $loaderEntries) {
            $path = Get-DDSafePath $Root $entry.Relative
            if ((Test-Path -LiteralPath $path) -and
                (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-DDHash $path) -ne $entry.SHA256)) {
                $keepLoader = $true
            }
        }
    }
    if ((Test-Path -LiteralPath $ready -PathType Leaf) -and -not (Test-Path -LiteralPath $paths[-1]) -and
        (Test-Path -LiteralPath $plugin) -and
        (-not (Test-Path -LiteralPath $plugin -PathType Leaf) -or (Get-DDHash $plugin) -ne $record.PluginSHA256)) {
        throw 'Plugin differs from the installation journal. It was preserved.'
    }
    Assert-DDEditorClosed $Root
    foreach ($i in $order) {
        if (-not (Test-Path -LiteralPath $ready -PathType Leaf) -or (Test-Path -LiteralPath $paths[$i])) { continue }
        $entry = $entries[$i]
        if ($entry.Relative -ne $script:DDPlugin -and $keepLoader) { continue }
        $path = Get-DDSafePath $Root $entry.Relative
        if ((Test-Path -LiteralPath $path -PathType Leaf) -and (Get-DDHash $path) -eq $entry.SHA256) {
            Remove-Item -LiteralPath $path -Force
        }
    }
    if ($keepLoader) { Write-Warning 'Preserved shared or modified BepInEx installation.' }
    if (Test-Path -LiteralPath $stage -PathType Container) {
        if (Test-Path -LiteralPath $ready -PathType Leaf) { Remove-Item -LiteralPath $ready -Force }
        foreach ($path in $paths) {
            if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path -Force }
        }
        # Keep unexpected files even inside the private staging directory.
        if (-not @(Get-ChildItem -LiteralPath $stage -Force).Count) { [IO.Directory]::Delete($stage) }
    }
    Remove-Item -LiteralPath (Get-DDSafePath $Root $script:DDJournal) -Force
}

function Invoke-DDInstall([string]$Root, [string]$Plugin, [string]$Loader, [string]$PluginHash) {
    $journal = Get-DDSafePath $Root $script:DDJournal
    if (Test-Path -LiteralPath $journal) { throw 'Existing installation or interrupted transaction. Run Uninstall.ps1 first.' }
    if (Test-Path -LiteralPath (Get-DDSafePath $Root 'DDOptimizer-install.json')) {
        throw 'Alpha installation detected. Remove it using its matching uninstall procedure first.'
    }
    if (Test-DDOtherExtensions $Root) {
        # Existing extensions are supported only with the verified loader. Reject any known DDOptimizer duplicate.
        $plugins = Get-DDSafePath $Root 'BepInEx/plugins'
        if ((Test-Path -LiteralPath $plugins -PathType Container) -and
            @(Get-ChildItem -LiteralPath $plugins -Force | Where-Object { $_.PSIsContainer }).Count) {
            throw 'Plugin subdirectories prevent reliable duplicate detection. Use an isolated installation.'
        }
        if ((Get-DDLoaderState $Root) -ne 'Pinned') { throw 'Extensions require a complete matching BepInEx installation.' }
        foreach ($candidate in @(Get-ChildItem -LiteralPath $plugins -File -Filter '*.dll' -ErrorAction SilentlyContinue)) {
            if ($candidate.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked plugins are unsupported.' }
            # Reading an assembly identity does not load or execute it.
            try { $identity = [Reflection.AssemblyName]::GetAssemblyName($candidate.FullName) }
            catch { throw 'An existing plugin identity could not be verified.' }
            if ($identity.Name -eq 'DDOptimizer') { throw 'Another DDOptimizer plugin was found.' }
        }
    }
    $loaderState = Get-DDLoaderState $Root
    if ($loaderState -eq 'Conflict') { throw 'Existing loader is incomplete or modified. No files replaced.' }
    if ((Get-DDHash $Plugin) -ne $PluginHash) { throw 'Plugin does not match the build report.' }
    $entries = @()
    if ($loaderState -eq 'Absent') { $entries += @(Get-DDLoaderEntries) }
    $entries += [pscustomobject]@{ Relative = $script:DDPlugin; SHA256 = $PluginHash }
    foreach ($entry in $entries) {
        $path = Get-DDSafePath $Root $entry.Relative
        if (Test-Path -LiteralPath $path) { throw 'An installation destination already exists.' }
    }
    $stageName = '.ddoptimizer-stage-' + [guid]::NewGuid().ToString('N')
    $record = @{ Version = '0.2.0'; Stage = $stageName; OwnsLoader = ($loaderState -eq 'Absent'); PluginSHA256 = $PluginHash }
    $pending = Get-DDSafePath $Root ($stageName + '.json')
    Assert-DDEditorClosed $Root
    $pendingCreated = $false
    try {
        $stream = [IO.File]::Open($pending, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        $pendingCreated = $true
        try {
            $bytes = [Text.Encoding]::UTF8.GetBytes(($record | ConvertTo-Json -Compress))
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        } finally { $stream.Dispose() }
        [IO.File]::Move($pending, $journal)
    } finally {
        if ($pendingCreated -and (Test-Path -LiteralPath $pending -PathType Leaf)) { Remove-Item -LiteralPath $pending -Force }
    }
    try {
        $stage = Get-DDSafePath $Root $stageName
        [IO.Directory]::CreateDirectory($stage) | Out-Null
        for ($i = 0; $i -lt $entries.Count; $i++) {
            $entry = $entries[$i]
            $source = if ($entry.Relative -eq $script:DDPlugin) { $Plugin } else { Join-Path $Loader $entry.Relative }
            $staged = Join-Path $stage "$i.new"
            [IO.File]::Copy($source, $staged, $false)
            if ((Get-DDHash $staged) -ne $entry.SHA256) { throw 'Staged file hash mismatch.' }
        }
        Assert-DDEditorClosed $Root
        [IO.File]::Open((Join-Path $stage 'ready'), [IO.FileMode]::CreateNew).Dispose()
        # The plugin is ready before Doorstop becomes visible in a fresh installation.
        $order = @(0..($entries.Count - 1) | Sort-Object -Property @{ Expression = { $entries[$_].Relative -eq 'winhttp.dll' } })
        foreach ($i in $order) {
            $destination = Get-DDSafePath $Root $entries[$i].Relative
            [IO.Directory]::CreateDirectory((Split-Path -Parent $destination)) | Out-Null
            [IO.File]::Move((Join-Path $stage "$i.new"), $destination)
        }
    } catch {
        # The journal is kept so that interrupted installs can use the same validated recovery path.
        throw 'Installation did not complete. Close the editor and run Uninstall.ps1 to recover.'
    }
}

function Enter-DDDeploymentLock([string]$Root) {
    $lock = Get-DDSafePath $Root 'DDOptimizer-0.2.lock'
    [IO.FileStream]::new($lock, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite,
        [IO.FileShare]::None, 1, [IO.FileOptions]::DeleteOnClose)
}
