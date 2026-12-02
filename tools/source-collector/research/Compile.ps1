function Build-DDResearchAnalyzer([string]$Dotnet, [string]$Loader, [string]$BuildDirectory,
    [string[]]$ExtraSources = @(), [string]$EntryPoint = 'DDResearch.ResearchProgram') {
    $sdk = Split-Path -Parent $Dotnet
    $compiler = Join-Path $sdk ('sdk/' + $script:DDDependencies.SdkVersion + '/Roslyn/bincore/csc.dll')
    $packs = @(Get-ChildItem -LiteralPath (Join-Path $sdk 'packs/Microsoft.NETCore.App.Ref') -Directory | Where-Object Name -like '8.0.*')
    if ($packs.Count -ne 1 -or -not (Test-Path -LiteralPath $compiler -PathType Leaf)) { throw 'research-sdk-layout' }
    [IO.Directory]::CreateDirectory($BuildDirectory) | Out-Null
    $cecil = Join-Path $Loader 'BepInEx/core/Mono.Cecil.dll'
    $dll = Join-Path $BuildDirectory 'DDResearch.dll'
    $refs = @(Get-ChildItem -LiteralPath (Join-Path $packs[0].FullName 'ref/net8.0') -File -Filter '*.dll' |
        Sort-Object Name | ForEach-Object { '/reference:' + $_.FullName })
    $sourcePaths = @('Report.cs', 'Symbols.cs', 'ControlFlow.cs', 'Analyzer.cs', 'ResearchProgram.cs') |
        ForEach-Object { Join-Path $PSScriptRoot $_ }
    $arguments = @('/nologo', '/noconfig', '/nostdlib+', '/target:exe', '/langversion:12', '/nullable:enable',
        '/optimize+', '/deterministic+', '/warnaserror+', "/out:$dll", "/reference:$cecil", "/main:$EntryPoint")
    $diagnostics = @(& $Dotnet $compiler @arguments @refs @sourcePaths @ExtraSources 2>&1)
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $dll -PathType Leaf)) {
        $codes = @([regex]::Matches(($diagnostics -join "`n"), '\bCS\d{4}\b') | ForEach-Object Value | Select-Object -Unique)
        throw ('research-compile ' + ($codes -join ','))
    }
    Copy-Item -LiteralPath $cecil -Destination $BuildDirectory
    $runtimeConfig = '{"runtimeOptions":{"tfm":"net8.0","framework":{"name":"Microsoft.NETCore.App","version":"8.0.0"}}}'
    [IO.File]::WriteAllText((Join-Path $BuildDirectory 'DDResearch.runtimeconfig.json'), $runtimeConfig)
    $dll
}
