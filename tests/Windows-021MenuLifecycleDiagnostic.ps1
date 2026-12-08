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
    $result=[ordered]@{
        Schema=1
        Revision=$env:GITHUB_SHA
        ReadOnly=$true
        AssemblySHA256=(Get-FileHash -LiteralPath $installation.Assembly -Algorithm SHA256).Hash
        Candidates=@($rows|Sort-Object Type|Select-Object -First 200)
    }
    $result|ConvertTo-Json -Depth 8|Set-Content -LiteralPath $OutputPath -Encoding UTF8
}finally{$module.Dispose()}
