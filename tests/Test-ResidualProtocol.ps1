$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../tools/benchmark/ResidualProtocol.ps1')
$name='static-initial'
$meta=@('M',$name,'2026-12-05T00:00:00.0000000Z',1,1920,1080,1,1,-1,1,1,1,1,3,0,(('A'*64)+'|855|683|126'),1,120,'1.5',180,0,0,40,40,0,0,25,886,886,0,0,0,0,'1.0.0.0','observed','observed',0)
$texture=@('T',12,'T2',32,32,'RGBA32',1,1,8192,4096,1,1,1,-1,'Tex2D')
$sprite=@('S',22,12,1)
$end=@('Z',12,1,1,0,0,0)
$rows=@(($meta -join [char]9),($texture -join [char]9),($sprite -join [char]9),($end -join [char]9))
$valid=Test-DDResidualText ($rows -join [Environment]::NewLine) $name
if(-not $valid.Settled -or $valid.TextureCount -ne 1){throw 'residual-valid-fixture'}
foreach($bad in @((@($rows[0],$rows[1],$rows[1],$rows[2],$rows[3]) -join [Environment]::NewLine), (($rows -join [Environment]::NewLine).Replace('RGBA32','C:\private')), (($rows -join [Environment]::NewLine).Replace('static-initial','animated-1')))){
    $rejected=$false;try{Test-DDResidualText $bad $name|Out-Null}catch{$rejected=$true}
    if(-not $rejected){throw 'residual-invalid-fixture'}
}
Write-Output 'PASS P5.1 bounded snapshot transport: valid, duplicate, privacy, wrong boundary.'
