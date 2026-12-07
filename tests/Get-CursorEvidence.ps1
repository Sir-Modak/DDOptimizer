[CmdletBinding()]
param($Installation,[string]$Core,[string]$Output)
$ErrorActionPreference='Stop'
[void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Join-Path $Core 'Mono.Cecil.dll')))
$asm=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($Installation.Assembly)
try{
    $methods=@(foreach($type in $asm.MainModule.GetTypes()){
        foreach($method in $type.Methods){
            if(-not $method.HasBody){continue}
            $hits=@($method.Body.Instructions|Where-Object {$_.Operand -is [Mono.Cecil.MethodReference] -and $_.Operand.FullName -match 'UnityEngine.Cursor::SetCursor\('})
            if(-not $hits.Count){continue}
            if($method.Body.Instructions.Count -gt 1000){throw 'cursor-body-limit'}
            [ordered]@{Method=$method.FullName;Calls=@($hits|ForEach-Object Offset);Flow=@(foreach($i in $method.Body.Instructions){
                $op=$i.Operand
                $safe=if($op -is [Mono.Cecil.MethodReference] -or $op -is [Mono.Cecil.FieldReference] -or $op -is [Mono.Cecil.TypeReference]){$op.FullName}
                elseif($op -is [Mono.Cecil.Cil.Instruction]){'IL_{0:X4}' -f $op.Offset}
                elseif($op -is [string]){if($op -ceq 'transparent'){'transparent'}else{'[literal-redacted]'}}
                elseif($op -is [ValueType]){[string]$op}else{$null}
                [ordered]@{At=$i.Offset;Op=$i.OpCode.Name;Operand=$safe}
            })}
        }
    })
    [ordered]@{GameSHA256=$Installation.GameHash;Methods=$methods;PrefabOrigins='not-verified';CausalLink='not-established';RuntimeModified=$false}|ConvertTo-Json -Depth 10|Set-Content -LiteralPath $Output -Encoding UTF8
}finally{$asm.Dispose()}
