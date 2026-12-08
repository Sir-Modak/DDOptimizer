[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$BepInExZip)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '..\scripts\Deployment.ps1')
$expected='F881201B79DA03E513BF97CDF39607FFA7F9E0D31A519B1AEECA8EB60F8309E7'
if((Get-FileHash -LiteralPath $BepInExZip -Algorithm SHA256).Hash -cne $expected){throw 'integrity-source-bepinex'}
$work=New-DDWorkDirectory
try{
    $tampered=Join-Path $work 'tampered.zip'
    [IO.File]::Copy($BepInExZip,$tampered,$false)
    $stream=[IO.File]::Open($tampered,[IO.FileMode]::Append,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try{$stream.WriteByte(0);$stream.Flush($true)}finally{$stream.Dispose()}
    if((Get-FileHash -LiteralPath $tampered -Algorithm SHA256).Hash -ceq $expected){throw 'integrity-tamper-not-created'}
    $probe=Join-Path $work 'probe'
    [void][IO.Directory]::CreateDirectory($probe)
    $rejected=$false
    try{[void](Expand-DDLoader $probe $tampered)}
    catch{
        if($_.Exception.Message -like 'Dependency checksum mismatch*'){$rejected=$true}
        else{throw}
    }
    if(-not $rejected){throw 'integrity-tampered-bepinex-accepted'}
    Write-Host 'STATUS_BEPINEX_TAMPER_REJECTED=PASS'
}finally{
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
