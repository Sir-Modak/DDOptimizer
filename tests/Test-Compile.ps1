[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Dotnet,
    [Parameter(Mandatory)][string]$BepInExZip
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../scripts/Common.ps1')
$Dotnet = (Get-Item -LiteralPath $Dotnet).FullName
$sdk = Split-Path -Parent $Dotnet
$compiler = Join-Path $sdk ('sdk/' + $script:DDDependencies.SdkVersion + '/Roslyn/bincore/csc.dll')
$refPacks = @(Get-ChildItem -LiteralPath (Join-Path $sdk 'packs/Microsoft.NETCore.App.Ref') -Directory | Where-Object Name -like '8.0.*')
if ($refPacks.Count -ne 1) { throw 'Expected one .NET 8 reference pack in the isolated SDK.' }
$refs = @(Get-ChildItem -LiteralPath (Join-Path $refPacks[0].FullName 'ref/net8.0') -File -Filter '*.dll' |
    Sort-Object Name | ForEach-Object { '/reference:' + $_.FullName })
$work = New-DDWorkDirectory
try {
    $loader = Expand-DDLoader $work $BepInExZip
    $unity = Join-Path $work 'UnityEngine.dll'
    $options = @('/nologo', '/noconfig', '/nostdlib+', '/target:library', '/platform:anycpu', '/langversion:7.3',
        '/optimize+', '/deterministic+', '/debug-', '/warnaserror+')
    & $Dotnet $compiler @options @refs "/out:$unity" (Join-Path $PSScriptRoot 'UnityFixture.cs')
    if ($LASTEXITCODE -ne 0) { throw 'Unity fixture compilation failed.' }
    $refs += "/reference:$unity"
    $refs += @('BepInEx.dll', '0Harmony.dll') | ForEach-Object { '/reference:' + (Join-Path $loader "BepInEx/core/$_") }
    $hashes = @(foreach ($copy in 1..2) {
        $directory = Join-Path $work "$copy"
        [IO.Directory]::CreateDirectory($directory) | Out-Null
        $plugin = Join-Path $directory 'DDOptimizer.dll'
        & $Dotnet $compiler @options @refs "/out:$plugin" (Join-Path $PSScriptRoot '../src/DDOptimizer.cs') (Join-Path $PSScriptRoot '../src/ThumbnailPatch.cs') | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Plugin compilation against fixture failed.' }
        Get-DDHash $plugin
    })
    if ($hashes.Count -ne 2 -or $hashes[0] -ne $hashes[1]) { throw 'Fixture rebuild is not deterministic.' }
    Write-Host ('PASS C# fixture: deterministic SHA256 ' + $hashes[0] + ' against real BepInEx/Harmony and synthetic Unity API.')
    . (Join-Path $PSScriptRoot '../tools/source-collector/MethodBody.ps1')
    Add-Type -Path (Join-Path $loader 'BepInEx/core/Mono.Cecil.dll')
    $syntheticAssembly = [Mono.Cecil.AssemblyDefinition]::ReadAssembly($unity)
    try {
        $loaded = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($unity))
        foreach ($type in $syntheticAssembly.MainModule.GetTypes()) {
            foreach ($method in $type.Methods) {
                if (-not $method.HasBody) { continue }
                $hash = Get-DDMethodBodyHash $unity $method.RVA $method.Body.CodeSize
                $runtimeMethod = $loaded.ManifestModule.ResolveMethod($method.MetadataToken.ToInt32())
                $sha = [Security.Cryptography.SHA256]::Create()
                try { $expected = [BitConverter]::ToString($sha.ComputeHash($runtimeMethod.GetMethodBody().GetILAsByteArray())).Replace('-', '') }
                finally { $sha.Dispose() }
                if ($hash -ne $expected) { throw 'Fixture method IL hash differs from Reflection.' }
            }
        }
        Write-Host 'PASS local metadata: PE IL hashes match Reflection on synthetic methods.'
    } finally { $syntheticAssembly.Dispose() }
    foreach ($dll in Get-ChildItem -LiteralPath (Join-Path $loader 'BepInEx/core') -Filter '*.dll') {
        Copy-Item -LiteralPath $dll.FullName -Destination $work
    }
    $runner = Join-Path $work 'FixtureRunner.dll'
    $runtimeConfig = '{"runtimeOptions":{"tfm":"net8.0","framework":{"name":"Microsoft.NETCore.App","version":"8.0.0"}}}'
    [IO.File]::WriteAllText((Join-Path $work 'FixtureRunner.runtimeconfig.json'), $runtimeConfig)
    $runnerOptions = @($options | Where-Object { $_ -ne '/target:library' }) + '/target:exe'
    & $Dotnet $compiler @runnerOptions @refs "/out:$runner" (Join-Path $PSScriptRoot '../src/ThumbnailPatch.cs') (Join-Path $PSScriptRoot 'PatchFixture.cs')
    if ($LASTEXITCODE -ne 0) { throw 'IL fixture harness compilation failed.' }
    & $Dotnet $runner
    if ($LASTEXITCODE -ne 0) { throw 'IL fixture harness failed.' }

} finally { Remove-Item -LiteralPath $work -Recurse -Force }
