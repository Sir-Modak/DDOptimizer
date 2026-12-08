[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$OutputPath)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot '..\scripts\Deployment.ps1')
$installation=Find-DDInstallation ''
$cecil=Join-Path $installation.Root 'BepInEx\core\Mono.Cecil.dll'
if(-not(Test-Path -LiteralPath $cecil -PathType Leaf)){throw 'menu-diagnostic-cecil-missing'}
[Reflection.Assembly]::LoadFrom($cecil)|Out-Null
$module=[Mono.Cecil.ModuleDefinition]::ReadModule($installation.Assembly)
try{
    $rows=@()
    foreach($type in $module.Types){
        if($type.FullName -notmatch '(?i)menu|home|welcome|startscreen|lobby|player|display|playback|present|story|campaign|scene|output|multiwindow|window|screen|camera') { continue }
        $methods=@($type.Methods|Where-Object{
            $_.Name -match '(?i)menu|open|close|show|hide|start|editor|play|player|display|output|present|load|enable|disable|back|return|scene|story|campaign'
        }|ForEach-Object{
            [pscustomobject]@{
                Name=$_.Name
                Static=$_.IsStatic
                Return=[string]$_.ReturnType.FullName
                Parameters=@($_.Parameters|ForEach-Object{[string]$_.ParameterType.FullName})
                BodySize=if($_.HasBody){$_.Body.CodeSize}else{0}
            }
        })
        $fields=@($type.Fields|Where-Object{$_.Name -match '(?i)menu|panel|canvas|editor|player|display|output|screen|active|open|story|campaign|scene'}|ForEach-Object{
            [pscustomobject]@{Name=$_.Name;Type=[string]$_.FieldType.FullName;Static=$_.IsStatic}
        })
        $props=@($type.Properties|Where-Object{$_.Name -match '(?i)menu|active|open|editor|player|display|output|screen|story|campaign|scene'}|ForEach-Object{
            [pscustomobject]@{Name=$_.Name;Type=[string]$_.PropertyType.FullName}
        })
        if($methods.Count -or $fields.Count -or $props.Count -or $type.Name -match '(?i)menu'){
            $rows += [pscustomobject]@{Type=$type.FullName;Methods=$methods;Fields=$fields;Properties=$props}
        }
    }
    $plugin=Join-Path $installation.Root 'BepInEx\plugins\DDOptimizer.dll'
    $journal=Join-Path $installation.Root 'DDOptimizer-0.2-install.json'
    $installState=[ordered]@{
        PluginExists=(Test-Path -LiteralPath $plugin -PathType Leaf)
        PluginSHA256=if(Test-Path -LiteralPath $plugin -PathType Leaf){(Get-FileHash -LiteralPath $plugin -Algorithm SHA256).Hash}else{'absent'}
        PluginAssemblyVersion=if(Test-Path -LiteralPath $plugin -PathType Leaf){[string]([Reflection.AssemblyName]::GetAssemblyName($plugin).Version)}else{$null}
        PluginBepInVersion=$null
        JournalExists=(Test-Path -LiteralPath $journal -PathType Leaf)
        JournalValid=$false
        JournalVersion=$null
        JournalPluginSHA256=$null
        JournalOwnsLoader=$null
        JournalStageReady=$null
        JournalStageItemCount=$null
        LoaderState=(Get-DDLoaderState $installation.Root)
        OtherExtensions=(Test-DDOtherExtensions $installation.Root)
        DeploymentLockPresent=(Test-Path -LiteralPath (Join-Path $installation.Root 'DDOptimizer-0.2.lock'))
    }
    if($installState.PluginExists){
        $pluginModule=$null
        try{
            $pluginModule=[Mono.Cecil.ModuleDefinition]::ReadModule($plugin)
            $attr=@($pluginModule.Assembly.CustomAttributes|Where-Object{$_.AttributeType.FullName -eq 'BepInEx.BepInPlugin'}|Select-Object -First 1)
            if($attr.Count -eq 1 -and $attr[0].ConstructorArguments.Count -ge 3){
                $installState.PluginBepInVersion=[string]$attr[0].ConstructorArguments[2].Value
            }
        }finally{if($pluginModule){$pluginModule.Dispose()}}
    }
    if($installState.JournalExists){
        try{
            $record=Read-DDJournal $installation.Root
            $installState.JournalValid=$true
            $installState.JournalVersion=[string]$record.Version
            $installState.JournalPluginSHA256=[string]$record.PluginSHA256
            $installState.JournalOwnsLoader=[bool]$record.OwnsLoader
            $stage=Join-Path $installation.Root ([string]$record.Stage)
            $installState.JournalStageReady=(Test-Path -LiteralPath (Join-Path $stage 'ready') -PathType Leaf)
            $installState.JournalStageItemCount=if(Test-Path -LiteralPath $stage -PathType Container){@(Get-ChildItem -LiteralPath $stage -Force).Count}else{-1}
        }catch{
            $installState.JournalValid=$false
        }
    }
    $result=[ordered]@{
        Schema=1
        Revision=$env:GITHUB_SHA
        ReadOnly=$true
        AssemblySHA256=(Get-FileHash -LiteralPath $installation.Assembly -Algorithm SHA256).Hash
        InstalledState=$installState
        Candidates=@($rows|Sort-Object Type|Select-Object -First 200)
    }
    $result|ConvertTo-Json -Depth 8|Set-Content -LiteralPath $OutputPath -Encoding UTF8
}finally{$module.Dispose()}
