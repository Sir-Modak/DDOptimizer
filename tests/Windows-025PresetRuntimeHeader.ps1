[CmdletBinding()]
param()

$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '..\scripts\Deployment.ps1')
. (Join-Path $PSScriptRoot '..\installer\payload\UserPreset.ps1')

function New-TestBytes([string]$Version,[string]$Enabled='true'){
    $text=@(
        ('## Settings file was created by plugin DD Optimizer v'+$Version),
        '## Plugin GUID: org.ddoptimizer.core',
        '',
        '[General]',
        ('Enabled = '+$Enabled),
        '',
        '[Performance]',
        'MaxFPS = 0',
        'OverrideVSync = false',
        ''
    ) -join [Environment]::NewLine
    [Text.UTF8Encoding]::new($false).GetBytes($text)
}
function Rewrite-VersionHeader([byte[]]$Bytes,[string]$Version){
    $utf=[Text.UTF8Encoding]::new($false,$true)
    $text=$utf.GetString($Bytes)
    $pattern='(?m)^## Settings file was created by plugin DD Optimizer v[^\r\n]+
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllBytes($Path,$Bytes)
}
function New-TxnFixture([string]$Name,[byte[]]$Current,[byte[]]$Before,[byte[]]$After,[byte[]]$Native){
    $base=Join-Path $env:SystemDrive ('DDO-E2E-025HDR-'+[guid]::NewGuid().ToString('N').Substring(0,8))
    $root=Join-Path $base $Name
    [void][IO.Directory]::CreateDirectory($root)
    $cfg=Get-DDSafePath $root $script:DDPresetRelative
    $dir=Get-DDSafePath $root $script:DDPresetJournal
    [void][IO.Directory]::CreateDirectory($dir)
    Write-Bytes $cfg $Current
    Write-Bytes (Join-Path $dir 'before.cfg') $Before
    Write-Bytes (Join-Path $dir 'after.cfg') $After
    Write-Bytes (Join-Path $dir 'native.cfg') $Native
    $record=[ordered]@{
        Schema=1
        PluginSHA256=$script:DDPresetPlugin
        Diagnostic=$false
        BeforeExists=$true
        BeforeHash=Get-DDPresetHash $Before
        AfterHash=Get-DDPresetHash $After
        NativeHash=Get-DDPresetHash $Native
    }
    [IO.File]::WriteAllText((Join-Path $dir 'transaction.json'),($record|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
    [pscustomobject]@{Base=$base;Root=$root;Cfg=$cfg;Dir=$dir;Record=$record}
}

$old=$env:DDOPTIMIZER_E2E_ROOT
$roots=@()
try{
    $before=New-TestBytes '0.2.1'
    $after=Convert-DDPresetBytes $before $false
    $native=$after
    $runtime=Rewrite-VersionHeader $after '0.2.5'

    $apply=New-TxnFixture 'apply' $runtime $before $after $native
    $roots+=$apply.Base
    $env:DDOPTIMIZER_E2E_ROOT=$apply.Root
    $txn=Invoke-DDPresetApply $apply.Root '' '' $false
    if(-not $txn -or (Get-DDPresetHash ([IO.File]::ReadAllBytes($apply.Cfg))) -cne (Get-DDPresetHash $runtime)){
        throw 'preset-runtime-header-apply'
    }
    Write-Host 'PRESET_RUNTIME_HEADER_APPLY=PASS'

    $restore=New-TxnFixture 'restore' $runtime $before $after $native
    $roots+=$restore.Base
    $env:DDOPTIMIZER_E2E_ROOT=$restore.Root
    if(-not (Restore-DDPreset $restore.Root)){throw 'preset-runtime-header-restore-false'}
    if((Get-DDPresetHash ([IO.File]::ReadAllBytes($restore.Cfg))) -cne (Get-DDPresetHash $before)){
        throw 'preset-runtime-header-restore-bytes'
    }
    if(Test-Path -LiteralPath $restore.Dir){throw 'preset-runtime-header-restore-journal'}
    Write-Host 'PRESET_RUNTIME_HEADER_RESTORE=PASS'

    $changed=Change-GeneralEnabled $runtime 'false'
    $conflict=New-TxnFixture 'conflict' $changed $before $after $native
    $roots+=$conflict.Base
    $env:DDOPTIMIZER_E2E_ROOT=$conflict.Root
    $threw=$false
    try{[void](Restore-DDPreset $conflict.Root)}catch{
        if($_.Exception.Message -cne 'preset-restore-conflict-backup-preserved'){throw}
        $threw=$true
    }
    if(-not $threw){throw 'preset-runtime-header-setting-change-not-rejected'}
    if((Get-DDPresetHash ([IO.File]::ReadAllBytes($conflict.Cfg))) -cne (Get-DDPresetHash $changed) -or
       -not(Test-Path -LiteralPath $conflict.Dir -PathType Container)){
        throw 'preset-runtime-header-conflict-mutated'
    }
    Write-Host 'PRESET_RUNTIME_HEADER_REAL_SETTING_CHANGE_REJECTED=PASS'
}finally{
    if($null -eq $old){Remove-Item Env:DDOPTIMIZER_E2E_ROOT -ErrorAction SilentlyContinue}else{$env:DDOPTIMIZER_E2E_ROOT=$old}
    foreach($root in $roots){if(Test-Path -LiteralPath $root){Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue}}
}

    if(([regex]::Matches($text,$pattern)).Count -ne 1){throw 'preset-runtime-header-fixture-header'}
    $text=[regex]::Replace($text,$pattern,('## Settings file was created by plugin DD Optimizer v'+$Version))
    $utf.GetBytes($text)
}
function Change-GeneralEnabled([byte[]]$Bytes,[string]$Value){
    $utf=[Text.UTF8Encoding]::new($false,$true)
    $text=$utf.GetString($Bytes)
    $pattern='(?ms)(^\[General\][^\[]*?^Enabled\s*=\s*)true\s*
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllBytes($Path,$Bytes)
}
function New-TxnFixture([string]$Name,[byte[]]$Current,[byte[]]$Before,[byte[]]$After,[byte[]]$Native){
    $base=Join-Path $env:SystemDrive ('DDO-E2E-025HDR-'+[guid]::NewGuid().ToString('N').Substring(0,8))
    $root=Join-Path $base $Name
    [void][IO.Directory]::CreateDirectory($root)
    $cfg=Get-DDSafePath $root $script:DDPresetRelative
    $dir=Get-DDSafePath $root $script:DDPresetJournal
    [void][IO.Directory]::CreateDirectory($dir)
    Write-Bytes $cfg $Current
    Write-Bytes (Join-Path $dir 'before.cfg') $Before
    Write-Bytes (Join-Path $dir 'after.cfg') $After
    Write-Bytes (Join-Path $dir 'native.cfg') $Native
    $record=[ordered]@{
        Schema=1
        PluginSHA256=$script:DDPresetPlugin
        Diagnostic=$false
        BeforeExists=$true
        BeforeHash=Get-DDPresetHash $Before
        AfterHash=Get-DDPresetHash $After
        NativeHash=Get-DDPresetHash $Native
    }
    [IO.File]::WriteAllText((Join-Path $dir 'transaction.json'),($record|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
    [pscustomobject]@{Base=$base;Root=$root;Cfg=$cfg;Dir=$dir;Record=$record}
}

$old=$env:DDOPTIMIZER_E2E_ROOT
$roots=@()
try{
    $before=New-TestBytes '0.2.1'
    $after=$before
    $native=$before
    $runtime=New-TestBytes '0.2.5'

    $apply=New-TxnFixture 'apply' $runtime $before $after $native
    $roots+=$apply.Base
    $env:DDOPTIMIZER_E2E_ROOT=$apply.Root
    $txn=Invoke-DDPresetApply $apply.Root '' '' $false
    if(-not $txn -or (Get-DDPresetHash ([IO.File]::ReadAllBytes($apply.Cfg))) -cne (Get-DDPresetHash $runtime)){
        throw 'preset-runtime-header-apply'
    }
    Write-Host 'PRESET_RUNTIME_HEADER_APPLY=PASS'

    $restore=New-TxnFixture 'restore' $runtime $before $after $native
    $roots+=$restore.Base
    $env:DDOPTIMIZER_E2E_ROOT=$restore.Root
    if(-not (Restore-DDPreset $restore.Root)){throw 'preset-runtime-header-restore-false'}
    if((Get-DDPresetHash ([IO.File]::ReadAllBytes($restore.Cfg))) -cne (Get-DDPresetHash $before)){
        throw 'preset-runtime-header-restore-bytes'
    }
    if(Test-Path -LiteralPath $restore.Dir){throw 'preset-runtime-header-restore-journal'}
    Write-Host 'PRESET_RUNTIME_HEADER_RESTORE=PASS'

    $changed=New-TestBytes '0.2.5' 'false'
    $conflict=New-TxnFixture 'conflict' $changed $before $after $native
    $roots+=$conflict.Base
    $env:DDOPTIMIZER_E2E_ROOT=$conflict.Root
    $threw=$false
    try{[void](Restore-DDPreset $conflict.Root)}catch{
        if($_.Exception.Message -cne 'preset-restore-conflict-backup-preserved'){throw}
        $threw=$true
    }
    if(-not $threw){throw 'preset-runtime-header-setting-change-not-rejected'}
    if((Get-DDPresetHash ([IO.File]::ReadAllBytes($conflict.Cfg))) -cne (Get-DDPresetHash $changed) -or
       -not(Test-Path -LiteralPath $conflict.Dir -PathType Container)){
        throw 'preset-runtime-header-conflict-mutated'
    }
    Write-Host 'PRESET_RUNTIME_HEADER_REAL_SETTING_CHANGE_REJECTED=PASS'
}finally{
    if($null -eq $old){Remove-Item Env:DDOPTIMIZER_E2E_ROOT -ErrorAction SilentlyContinue}else{$env:DDOPTIMIZER_E2E_ROOT=$old}
    foreach($root in $roots){if(Test-Path -LiteralPath $root){Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue}}
}

    if(([regex]::Matches($text,$pattern)).Count -ne 1){throw 'preset-runtime-header-fixture-setting'}
    $text=[regex]::Replace($text,$pattern,('$1'+$Value))
    $utf.GetBytes($text)
}
function Write-Bytes([string]$Path,[byte[]]$Bytes){
    [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllBytes($Path,$Bytes)
}
function New-TxnFixture([string]$Name,[byte[]]$Current,[byte[]]$Before,[byte[]]$After,[byte[]]$Native){
    $base=Join-Path $env:SystemDrive ('DDO-E2E-025HDR-'+[guid]::NewGuid().ToString('N').Substring(0,8))
    $root=Join-Path $base $Name
    [void][IO.Directory]::CreateDirectory($root)
    $cfg=Get-DDSafePath $root $script:DDPresetRelative
    $dir=Get-DDSafePath $root $script:DDPresetJournal
    [void][IO.Directory]::CreateDirectory($dir)
    Write-Bytes $cfg $Current
    Write-Bytes (Join-Path $dir 'before.cfg') $Before
    Write-Bytes (Join-Path $dir 'after.cfg') $After
    Write-Bytes (Join-Path $dir 'native.cfg') $Native
    $record=[ordered]@{
        Schema=1
        PluginSHA256=$script:DDPresetPlugin
        Diagnostic=$false
        BeforeExists=$true
        BeforeHash=Get-DDPresetHash $Before
        AfterHash=Get-DDPresetHash $After
        NativeHash=Get-DDPresetHash $Native
    }
    [IO.File]::WriteAllText((Join-Path $dir 'transaction.json'),($record|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
    [pscustomobject]@{Base=$base;Root=$root;Cfg=$cfg;Dir=$dir;Record=$record}
}

$old=$env:DDOPTIMIZER_E2E_ROOT
$roots=@()
try{
    $before=New-TestBytes '0.2.1'
    $after=$before
    $native=$before
    $runtime=New-TestBytes '0.2.5'

    $apply=New-TxnFixture 'apply' $runtime $before $after $native
    $roots+=$apply.Base
    $env:DDOPTIMIZER_E2E_ROOT=$apply.Root
    $txn=Invoke-DDPresetApply $apply.Root '' '' $false
    if(-not $txn -or (Get-DDPresetHash ([IO.File]::ReadAllBytes($apply.Cfg))) -cne (Get-DDPresetHash $runtime)){
        throw 'preset-runtime-header-apply'
    }
    Write-Host 'PRESET_RUNTIME_HEADER_APPLY=PASS'

    $restore=New-TxnFixture 'restore' $runtime $before $after $native
    $roots+=$restore.Base
    $env:DDOPTIMIZER_E2E_ROOT=$restore.Root
    if(-not (Restore-DDPreset $restore.Root)){throw 'preset-runtime-header-restore-false'}
    if((Get-DDPresetHash ([IO.File]::ReadAllBytes($restore.Cfg))) -cne (Get-DDPresetHash $before)){
        throw 'preset-runtime-header-restore-bytes'
    }
    if(Test-Path -LiteralPath $restore.Dir){throw 'preset-runtime-header-restore-journal'}
    Write-Host 'PRESET_RUNTIME_HEADER_RESTORE=PASS'

    $changed=New-TestBytes '0.2.5' 'false'
    $conflict=New-TxnFixture 'conflict' $changed $before $after $native
    $roots+=$conflict.Base
    $env:DDOPTIMIZER_E2E_ROOT=$conflict.Root
    $threw=$false
    try{[void](Restore-DDPreset $conflict.Root)}catch{
        if($_.Exception.Message -cne 'preset-restore-conflict-backup-preserved'){throw}
        $threw=$true
    }
    if(-not $threw){throw 'preset-runtime-header-setting-change-not-rejected'}
    if((Get-DDPresetHash ([IO.File]::ReadAllBytes($conflict.Cfg))) -cne (Get-DDPresetHash $changed) -or
       -not(Test-Path -LiteralPath $conflict.Dir -PathType Container)){
        throw 'preset-runtime-header-conflict-mutated'
    }
    Write-Host 'PRESET_RUNTIME_HEADER_REAL_SETTING_CHANGE_REJECTED=PASS'
}finally{
    if($null -eq $old){Remove-Item Env:DDOPTIMIZER_E2E_ROOT -ErrorAction SilentlyContinue}else{$env:DDOPTIMIZER_E2E_ROOT=$old}
    foreach($root in $roots){if(Test-Path -LiteralPath $root){Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue}}
}
