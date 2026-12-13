$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '../scripts/Deployment.ps1')
. (Join-Path $PSScriptRoot '../tools/benchmark/ReferencePlan.ps1')
$r=[ordered]@{Stage='metadata';Status='incomplete';Depots=@();StockCandidates=0;AllowlistSHA256=$null;EditorLaunched=$false}
$work=$null
try{
 Assert-DDWindows
 if($env:GITHUB_REF -cne 'refs/heads/experiment/static-texture-memory' -or $env:COMPUTERNAME -ine 'DESKTOP-CR6BKMP' -or $env:GITHUB_RUN_ATTEMPT -ne '1'){throw 'tex-stock-guard'}
 $i=Find-DDInstallation
 if($i.BuildId -cne '26266074'){throw 'tex-stock-build'}
 $steamApps=Split-Path -Parent (Split-Path -Parent $i.Root)
 $acf=Get-DDSafePath $steamApps 'appmanifest_1694430.acf'
 $vdf=[IO.File]::ReadAllText($acf)
 # Parse only InstalledDepots section, not other app/user metadata.
 $section=[regex]::Match($vdf,'(?s)"InstalledDepots"\s*\{(.*?)\n\s*\}\s*(?=\s*"[^"]+"\s*(?:\{|"))')
 # ACF is nested: use brace-depth scanner from exact section start.
 $start=[regex]::Match($vdf,'"InstalledDepots"\s*\{')
 if(-not $start.Success){throw 'tex-stock-installed-depots'}
 $pos=$start.Index+$start.Length;$depth=1;$end=$pos
 while($end -lt $vdf.Length -and $depth -gt 0){if($vdf[$end] -eq '{'){$depth++}elseif($vdf[$end] -eq '}'){$depth--};$end++}
 if($depth -ne 0){throw 'tex-stock-acf'}
 $block=$vdf.Substring($pos,$end-$pos-1)
 $installed=@([regex]::Matches($block,'(?s)"(\d{1,10})"\s*\{\s*"manifest"\s*"(\d{1,20})"[^{}]*\}'))
 if(-not $installed.Count){throw 'tex-stock-depot-parse'}
 $roots=@((Join-Path (Split-Path -Parent $steamApps) 'depotcache'),(Join-Path $steamApps 'depotcache'))
 foreach($key in @('HKCU:/Software/Valve/Steam','HKLM:/SOFTWARE/WOW6432Node/Valve/Steam','HKLM:/SOFTWARE/Valve/Steam')){
  $prop=Get-ItemProperty $key -ErrorAction SilentlyContinue
  if($prop){foreach($n in @('SteamPath','InstallPath')){if($prop.$n){$roots+=Join-Path $prop.$n 'depotcache'}}}
 }
 $roots=@($roots|Sort-Object -Unique)
 $files=@()
 foreach($m in $installed){
  $depot=$m.Groups[1].Value;$manifest=$m.Groups[2].Value;$name=$depot+'_'+$manifest+'.manifest'
  $found=$null
  foreach($dir in $roots){if(Test-Path -LiteralPath $dir -PathType Container){try{$p=Get-DDSafePath $dir $name;if(Test-Path -LiteralPath $p -PathType Leaf){$found=$p;break}}catch{}}}
  $r.Depots+=@([ordered]@{Depot=$depot;Manifest=$manifest;Cached=($null -ne $found);Bytes=if($found){(Get-Item -LiteralPath $found).Length}else{0}})
  if($found){$files+=@($found)}
 }
 if($files.Count -eq 0){throw 'tex-stock-no-manifest'}
 $work=New-DDWorkDirectory
 $csc=Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
 $exe=Join-Path $work 'TexV1Stock.exe'
 $diag=@(& $csc /nologo /target:exe /optimize+ /r:System.Drawing.dll ('/out:'+$exe) (Join-Path $PSScriptRoot 'TexV1Stock.cs') 2>&1)
 if($LASTEXITCODE -ne 0){$r.CompileCodes=@([regex]::Matches(($diag -join ' '),'\bCS\d{4}\b')|ForEach-Object Value);throw 'tex-stock-compile'}
 $out=Join-Path $work 'stock.tsv'
 $result=@(& $exe $i.Root $out @files)
 if($LASTEXITCODE -ne 0 -or ($result -join ' ') -cnotmatch '^TEX_STOCK_RESULT (\d+) (\d+) (\d+) (\d+)$'){$r.ParserResult=$result;throw 'tex-stock-parse'}
 $r.NameMatched=[int]$Matches[1];$r.ContentVerified=[int]$Matches[2];$r.StockCandidates=[int]$Matches[3];$r.AllowlistCount=[int]$Matches[4]
 $dest=Join-Path ([IO.Path]::GetTempPath()) ('ddoptimizer-tex-stock-'+$env:GITHUB_RUN_ID)
 Assert-DDDirectoryTree (Split-Path -Parent $dest)
 if(Test-Path -LiteralPath $dest){throw 'tex-stock-conflict'}
 [void][IO.Directory]::CreateDirectory($dest)
 [IO.File]::Copy($out,(Join-Path $dest 'stock.tsv'),$false)
 $r.AllowlistSHA256=Get-DDHash (Join-Path $dest 'stock.tsv')
 $r.StockRun=$env:GITHUB_RUN_ID
 $r.Aggregates=@(foreach($line in [IO.File]::ReadAllLines($out)){ $a=$line.Split([char]9);[ordered]@{Id=$a[0];Role=$a[1];Width=[int]$a[4];Height=[int]$a[5];Bytes=[long]$a[9];Depot=($a[11].Split(' ')[0])}})
 $r.Status='stock-prepared'
}catch{$r.Reason=if($_.Exception.Message -cmatch '^tex-[a-z0-9-]+$'){$_.Exception.Message}else{$_.Exception.GetType().Name}}
finally{if($work){Remove-Item -LiteralPath $work -Recurse -Force};Write-Output ('TEX_STOCK '+($r|ConvertTo-Json -Depth 6 -Compress))}
if($r.Status -cne 'stock-prepared'){throw 'tex-stock-incomplete'}
