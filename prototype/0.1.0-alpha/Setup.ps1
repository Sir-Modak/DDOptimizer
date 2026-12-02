param([switch]$Remove)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'FindRoot.ps1')
$desktop = [Environment]::GetFolderPath('Desktop')
$logFile = Join-Path $desktop 'DDOptimizer-Setup.log'
Start-Transcript -Path $logFile -Force | Out-Null
$work = $null
$created = New-Object 'System.Collections.Generic.List[string]'
$root = $null
try {
    $root = Find-DDRoot
    $managed = Join-Path $root 'Dynamic Dungeons Editor_Data\Managed'
    $dll = Join-Path $managed 'Assembly-CSharp.dll'
    $manifest = Join-Path $root 'DDOptimizer-install.json'
    $pluginRel = 'BepInEx\plugins\DDOptimizer.dll'
    $plugin = Join-Path $root $pluginRel
    $running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like '*Dynamic Dungeons*' })
    if ($running.Count -gt 0) { throw 'Close Dynamic Dungeons Editor before installing or uninstalling.' }
    function Hash([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash }
    function SafePath([string]$rel) {
        $full = [IO.Path]::GetFullPath((Join-Path $root $rel))
        if (-not $full.StartsWith($root.TrimEnd('\')+'\', [StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid manifest path.' }
        return $full
    }
    if ($Remove) {
        if (-not (Test-Path -LiteralPath $manifest)) { throw 'DD Optimizer installation manifest not found. No files removed.' }
        $record = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
        $pluginRecords = @($record.Files | Where-Object { $_.Relative -eq $pluginRel })
        if ($record.Version -ne '0.1.0-alpha' -or $pluginRecords.Count -gt 1) { throw 'Invalid installation manifest.' }
        $otherPlugins = @(Get-ChildItem -LiteralPath (Join-Path $root 'BepInEx\plugins') -Recurse -File -Filter '*.dll' -ErrorAction SilentlyContinue | Where-Object { $_.FullName -ne $plugin })
        $otherPatchers = @(Get-ChildItem -LiteralPath (Join-Path $root 'BepInEx\patchers') -Recurse -File -Filter '*.dll' -ErrorAction SilentlyContinue)
        $keepLoader = $otherPlugins.Count -gt 0 -or $otherPatchers.Count -gt 0
        $remaining = @()
        foreach ($entry in @($record.Files)) {
            $p = SafePath $entry.Relative
            if ($keepLoader -and $entry.Relative -ne $pluginRel) { Write-Host ('Preserved shared loader: '+$entry.Relative); continue }
            if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
            if ((Hash $p) -eq $entry.SHA256) { Remove-Item -LiteralPath $p -Force; Write-Host ('Removed '+$entry.Relative) }
            else { Write-Warning ('Modified file preserved: '+$entry.Relative); $remaining += $entry }
        }
        if ($remaining.Count) { @{Files=$remaining;Version=$record.Version} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $manifest -Encoding UTF8 }
        else { Remove-Item -LiteralPath $manifest -Force }
        Write-Host 'Uninstall finished. Generated logs and configuration are preserved.'
    } else {
        if ((Hash $dll) -ne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A') { throw 'Unsupported game build. No changes were made.' }
        if ((Test-Path -LiteralPath $manifest) -or (Test-Path -LiteralPath $plugin)) { throw 'DD Optimizer already exists. Run Uninstall.cmd first.' }
        $work = Join-Path ([IO.Path]::GetTempPath()) ('DDOptimizerInstall-'+[guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $work | Out-Null
        $loader = Join-Path $root 'BepInEx\core'
        $newLoader = -not ((Test-Path (Join-Path $loader 'BepInEx.dll')) -and (Test-Path (Join-Path $loader '0Harmony.dll')))
        $copyPlan = @()
        if ($newLoader) {
            if ((Test-Path (Join-Path $root 'winhttp.dll')) -or (Test-Path (Join-Path $root 'doorstop_config.ini')) -or (Test-Path (Join-Path $root 'BepInEx\core'))) { throw 'Another loader or incomplete loader installation was detected; refusing to overwrite it.' }
            $archiveName = 'BepInEx_win_x64_5.4.23.4.zip'
            $archive = Join-Path $PSScriptRoot $archiveName
            if (-not (Test-Path -LiteralPath $archive)) {
                $archive = Join-Path $work $archiveName
                [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                Write-Host 'Downloading official BepInEx 5.4.23.4 Windows x64 release...'
                Invoke-WebRequest -UseBasicParsing -Uri ('https://github.com/BepInEx/BepInEx/releases/download/v5.4.23.4/'+$archiveName) -OutFile $archive
            }
            Write-Host ('BepInEx archive SHA256: '+(Hash $archive))
            $unpacked = Join-Path $work 'loader'
            Expand-Archive -LiteralPath $archive -DestinationPath $unpacked
            $loader = Join-Path $unpacked 'BepInEx\core'
            if (-not (Test-Path (Join-Path $loader 'BepInEx.dll')) -or -not (Test-Path (Join-Path $loader '0Harmony.dll')) -or -not (Test-Path (Join-Path $unpacked 'winhttp.dll'))) { throw 'Unexpected BepInEx archive contents.' }
            foreach ($f in Get-ChildItem -LiteralPath $unpacked -Recurse -File -Force) {
                $relative = $f.FullName.Substring($unpacked.Length+1)
                $dest = SafePath $relative
                if (Test-Path -LiteralPath $dest) { throw ('Existing file would be overwritten: '+$relative) }
                $copyPlan += [pscustomobject]@{Source=$f.FullName;Relative=$relative}
            }
        }
        $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
        if (-not (Test-Path -LiteralPath $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
        if (-not (Test-Path -LiteralPath $csc)) { throw '.NET Framework C# compiler not found. No game files changed.' }
        $output = Join-Path $work 'DDOptimizer.dll'
        $refs = @('mscorlib.dll','System.dll','System.Core.dll','netstandard.dll','UnityEngine.dll','UnityEngine.CoreModule.dll','UnityEngine.VideoModule.dll') | ForEach-Object { Join-Path $managed $_ }
        $refs += @((Join-Path $loader 'BepInEx.dll'), (Join-Path $loader '0Harmony.dll'))
        foreach ($r in $refs) { if (-not (Test-Path -LiteralPath $r)) { throw ('Missing compile reference: '+$r) } }
        $compileArgs = @('/nologo','/target:library','/optimize+','/nostdlib+','/noconfig',('/out:'+$output))
        $compileArgs += @($refs | ForEach-Object { '/reference:'+$_ })
        $compileArgs += (Join-Path $PSScriptRoot 'DDOptimizer.cs')
        Write-Host 'Compiling DD Optimizer against installed Unity assemblies...'
        & $csc @compileArgs
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $output)) { throw 'Compilation failed. No game files changed.' }
        $copyPlan += [pscustomobject]@{Source=$output;Relative=$pluginRel}
        $records = @()
        foreach ($item in $copyPlan) {
            $dest = SafePath $item.Relative
            if (Test-Path -LiteralPath $dest) { throw ('File appeared during installation: '+$item.Relative) }
            New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
            $created.Add($dest)
            Copy-Item -LiteralPath $item.Source -Destination $dest
            $records += [pscustomobject]@{Relative=$item.Relative;SHA256=(Hash $dest)}
        }
        $created.Add($manifest)
        @{Version='0.1.0-alpha';Files=$records} | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $manifest -Encoding UTF8
        Write-Host 'Installed. Start the editor normally through Steam.'
        Write-Host 'Check BepInEx\LogOutput.log for "Video thumbnail optimization installed".'
    }
} catch {
    if (-not $Remove) { for ($i=$created.Count-1;$i -ge 0;$i--) { Remove-Item -LiteralPath $created[$i] -Force -ErrorAction SilentlyContinue } }
    Write-Host ('ERROR: '+$_) -ForegroundColor Red
    exit 1
} finally {
    if ($work -and (Test-Path -LiteralPath $work)) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue }
    Stop-Transcript | Out-Null
}
