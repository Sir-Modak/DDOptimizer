[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputDirectory)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../../scripts/Common.ps1')
$installation = Find-DDInstallation
$work = New-DDWorkDirectory
try {
    $loader = Expand-DDLoader $work
    [void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Join-Path $loader 'BepInEx/core/Mono.Cecil.dll')))
    $assembly = [Mono.Cecil.AssemblyDefinition]::ReadAssembly($installation.Assembly)
    try {
        $all = @($assembly.MainModule.GetTypes())
        $handler = $all | Where-Object FullName -CEQ 'DynamicDungeons.FileHandling.OpenFileHandler'
        $load = @($handler.Methods | Where-Object { $_.Name -eq 'Load' -and $_.Parameters.Count -eq 5 })
        if ($load.Count -ne 1) { throw 'research-load-signature' }
        $target = $load[0].FullName
        $methods = @(foreach ($type in $all) {
            foreach ($m in $type.Methods) {
                if (-not $m.HasBody) { continue }
                $direct = @($m.Body.Instructions | Where-Object { $_.Operand -is [Mono.Cecil.MethodReference] -and $_.Operand.FullName -ceq $target })
                $related = ($type.FullName -match '^DynamicDungeons\.FileHandling\.(?:OpenFileHandler|FileHandler)(?:/|$)' -and
                    ($m.Name -match 'Load|MoveNext|Cache|Invoke' -or $type.Name -match 'Load|DisplayClass'))
                if (-not $direct.Count -and -not $related) { continue }
                if ($m.Body.Instructions.Count -gt 1500) { throw 'research-load-body-limit' }
                [ordered]@{
                    Method = $m.FullName; DirectCalls = @($direct | ForEach-Object Offset)
                    Flow = @(foreach ($i in $m.Body.Instructions) {
                        $op = $i.Operand
                        $safe = if ($op -is [Mono.Cecil.MethodReference] -or $op -is [Mono.Cecil.FieldReference] -or $op -is [Mono.Cecil.TypeReference]) { [string]$op.FullName }
                            elseif ($op -is [Mono.Cecil.Cil.Instruction]) { 'IL_{0:X4}' -f $op.Offset }
                            elseif ($op -is [Mono.Cecil.Cil.Instruction[]]) { @($op | ForEach-Object { 'IL_{0:X4}' -f $_.Offset }) }
                            elseif ($op -is [Mono.Cecil.Cil.VariableDefinition] -or $op -is [Mono.Cecil.ParameterDefinition]) { [string]$op.Index }
                            elseif ($op -is [string]) { '[literal-redacted]' }
                            elseif ($op -is [ValueType]) { [string]$op }
                            else { $null }
                        [ordered]@{ At = $i.Offset; Op = $i.OpCode.Name; Operand = $safe }
                    })
                }
            }
        })
        if ($methods.Count -lt 2 -or $methods.Count -gt 200) { throw 'research-load-method-count' }
        $json = [ordered]@{ Status = 'verified-metadata'; GameSHA256 = $installation.GameHash; Target = $target; Methods = $methods } | ConvertTo-Json -Depth 9
        if ([Text.Encoding]::UTF8.GetByteCount($json) -gt 8388608) { throw 'research-load-report-limit' }
        if ((Get-DDHash $installation.Assembly) -cne $installation.GameHash) { throw 'research-load-assembly-changed' }
        [void][IO.Directory]::CreateDirectory($OutputDirectory)
        [IO.File]::WriteAllText((Join-Path $OutputDirectory 'scene-preflight.json'), $json, [Text.UTF8Encoding]::new($false))
        Write-Output ('Verified load flow: ' + $methods.Count + ' methods.')
    } finally { $assembly.Dispose() }
} finally { Remove-Item -LiteralPath $work -Recurse -Force }
