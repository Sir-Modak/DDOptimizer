[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$OutputPath)
$ErrorActionPreference='Stop'
# Post-live verification remains read-only.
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
        EditorProcessCount=@(Get-Process -Name 'Dynamic Dungeons Editor' -ErrorAction SilentlyContinue).Count
        ConfigSHA256=if(Test-Path -LiteralPath (Join-Path $installation.Root 'BepInEx\config\org.ddoptimizer.core.cfg') -PathType Leaf){
            (Get-FileHash -LiteralPath (Join-Path $installation.Root 'BepInEx\config\org.ddoptimizer.core.cfg') -Algorithm SHA256).Hash
        }else{'absent'}
        PresetTransactionSHA256=if(Test-Path -LiteralPath (Join-Path $installation.Root 'DDOptimizer-0.2-gui-preset\transaction.json') -PathType Leaf){
            (Get-FileHash -LiteralPath (Join-Path $installation.Root 'DDOptimizer-0.2-gui-preset\transaction.json') -Algorithm SHA256).Hash
        }else{'absent'}
        ScenarioProbeSHA256=if(Test-Path -LiteralPath (Join-Path $installation.Root 'BepInEx\plugins\DDScenario.dll') -PathType Leaf){
            (Get-FileHash -LiteralPath (Join-Path $installation.Root 'BepInEx\plugins\DDScenario.dll') -Algorithm SHA256).Hash
        }else{'absent'}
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
    function Get-AllTypeDefinitions($types){
        foreach($type in $types){
            $type
            if($type.HasNestedTypes){Get-AllTypeDefinitions $type.NestedTypes}
        }
    }
    function Format-ILOperand($operand){
        if($null -eq $operand){return $null}
        if($operand -is [Mono.Cecil.MethodReference]){return ('method:'+([string]$operand.FullName))}
        if($operand -is [Mono.Cecil.FieldReference]){return ('field:'+([string]$operand.FullName))}
        if($operand -is [Mono.Cecil.TypeReference]){return ('type:'+([string]$operand.FullName))}
        if($operand -is [Mono.Cecil.Cil.Instruction]){return ('IL_'+('{0:X4}' -f $operand.Offset))}
        if($operand -is [Mono.Cecil.Cil.Instruction[]]){return (@($operand|ForEach-Object{'IL_'+('{0:X4}' -f $_.Offset)}) -join ',')}
        if($operand -is [string]){
            $value=($operand -replace '[\x00-\x1F]',' ')
            if($value.Length -gt 160){$value=$value.Substring(0,160)}
            return ('str:'+$value)
        }
        $value=[string]$operand
        if($value.Length -gt 200){$value=$value.Substring(0,200)}
        $value
    }
    function Get-ILView($method){
        if(-not $method.HasBody){return @()}
        @($method.Body.Instructions|Select-Object -First 320|ForEach-Object{
            [pscustomobject]@{
                Offset=('IL_'+('{0:X4}' -f $_.Offset))
                Op=[string]$_.OpCode.Code
                Operand=Format-ILOperand $_.Operand
            }
        })
    }
    $allTypes=@(Get-AllTypeDefinitions $module.Types)
    $multi=@($allTypes|Where-Object FullName -eq 'DynamicDungeons.MultiWindowSystem.MultiWindow')
    $pluginInterface=@($allTypes|Where-Object FullName -eq 'DynamicDungeons.MultiWindowSystem.PluginInterface')
    $showMachines=@($allTypes|Where-Object{
        $_.FullName -like 'DynamicDungeons.MultiWindowSystem.MultiWindow/*' -and $_.Name -match 'ShowWindow'
    })
    $playerWindow=[ordered]@{
        MultiWindowCount=$multi.Count
        PluginInterfaceCount=$pluginInterface.Count
        StateMachineTypes=@($showMachines|ForEach-Object{[string]$_.FullName})
        MultiWindowFields=if($multi.Count -eq 1){@($multi[0].Fields|ForEach-Object{
            [pscustomobject]@{Name=$_.Name;Type=[string]$_.FieldType.FullName;Static=$_.IsStatic}
        })}else{@()}
        Methods=@()
    }
    $targets=@()
    if($multi.Count -eq 1){$targets+=@($multi[0].Methods|Where-Object{$_.Name -in @('.ctor','Awake','Start','OnEnable','OnDisable','ShowWindow','HideWindow','HideProjectedWindow','OnSceneTransition','get_IsPlayerWindowShown','set_IsPlayerWindowShown')})}
    if($pluginInterface.Count -eq 1){$targets+=@($pluginInterface[0].Methods|Where-Object{$_.Name -in @('Start','StartWindow','StartFullscreenById','StartWindowById','ShowBorderlessWindow','ShowExternalWindow','CloseExternalWindow')})}
    foreach($state in $showMachines){$targets+=@($state.Methods|Where-Object{$_.Name -in @('MoveNext','.ctor')})}
    $playerWindow.Methods=@($targets|ForEach-Object{
        [pscustomobject]@{
            Type=[string]$_.DeclaringType.FullName
            Name=$_.Name
            Static=$_.IsStatic
            Return=[string]$_.ReturnType.FullName
            Parameters=@($_.Parameters|ForEach-Object{[string]$_.ParameterType.FullName})
            BodySize=if($_.HasBody){$_.Body.CodeSize}else{0}
            IL=Get-ILView $_
        }
    })
    $usageRows=@()
    foreach($type in $allTypes){
        foreach($method in @($type.Methods|Where-Object HasBody)){
            foreach($instruction in $method.Body.Instructions){
                $operand=$instruction.Operand
                $full=$null
                if($operand -is [Mono.Cecil.MethodReference] -or $operand -is [Mono.Cecil.FieldReference]){$full=[string]$operand.FullName}
                if(-not $full){continue}
                if($full -match 'DynamicDungeons\.MultiWindowSystem\.MultiWindow::(?:ShowWindow|HideWindow|get_IsPlayerWindowShown|set_IsPlayerWindowShown)' -or
                   $full -match 'DynamicDungeons\.MultiWindowSystem\.MultiWindow::<IsPlayerWindowShown>k__BackingField'){
                    $usageRows += [pscustomobject]@{
                        CallerType=[string]$method.DeclaringType.FullName
                        CallerMethod=[string]$method.Name
                        Offset=('IL_'+('{0:X4}' -f $instruction.Offset))
                        Op=[string]$instruction.OpCode.Code
                        Target=$full
                    }
                }
            }
        }
    }
    $playerWindow.Usages=@($usageRows|Sort-Object CallerType,CallerMethod,Offset)

    function Format-IlOperand($Operand) {
        if($null -eq $Operand){return $null}
        if($Operand -is [Mono.Cecil.MethodReference]){return ('method:'+([string]$Operand.FullName))}
        if($Operand -is [Mono.Cecil.FieldReference]){return ('field:'+([string]$Operand.FullName))}
        if($Operand -is [Mono.Cecil.TypeReference]){return ('type:'+([string]$Operand.FullName))}
        if($Operand -is [Mono.Cecil.ParameterDefinition]){return ('param:'+([string]$Operand.Index)+':'+([string]$Operand.ParameterType.FullName))}
        if($Operand -is [Mono.Cecil.Cil.VariableDefinition]){return ('var:'+([string]$Operand.Index)+':'+([string]$Operand.VariableType.FullName))}
        if($Operand -is [Mono.Cecil.Cil.Instruction]){return ('il_'+('{0:X4}' -f $Operand.Offset))}
        if($Operand -is [Mono.Cecil.Cil.Instruction[]]){return ('targets:'+(@($Operand|ForEach-Object{'il_'+('{0:X4}' -f $_.Offset)}) -join ','))}
        if($Operand -is [string]){return ('string:length='+$Operand.Length)}
        if($Operand -is [ValueType]){return ([string]$Operand)}
        return ('operand:'+([string]$Operand.GetType().FullName))
    }
    function Convert-IlMethod($Method) {
        [pscustomobject]@{
            Type=[string]$Method.DeclaringType.FullName
            Name=[string]$Method.Name
            Return=[string]$Method.ReturnType.FullName
            Parameters=@($Method.Parameters|ForEach-Object{[string]$_.ParameterType.FullName})
            Instructions=if($Method.HasBody){@($Method.Body.Instructions|ForEach-Object{
                [pscustomobject]@{
                    Offset=('IL_'+('{0:X4}' -f $_.Offset))
                    OpCode=[string]$_.OpCode.Code
                    Operand=Format-IlOperand $_.Operand
                }
            })}else{@()}
        }
    }
    $targetIl=@()
    $multi=@($module.Types|Where-Object FullName -eq 'DynamicDungeons.MultiWindowSystem.MultiWindow')
    if($multi.Count -eq 1){
        foreach($m in @($multi[0].Methods|Where-Object Name -in @('ShowWindow','HideWindow','OnSceneTransition'))){$targetIl+=Convert-IlMethod $m}
        foreach($nested in @($multi[0].NestedTypes|Where-Object Name -match '<ShowWindow>')){
            foreach($m in @($nested.Methods|Where-Object Name -eq 'MoveNext')){$targetIl+=Convert-IlMethod $m}
        }
    }
    $pluginInterface=@($module.Types|Where-Object FullName -eq 'DynamicDungeons.MultiWindowSystem.PluginInterface')
    if($pluginInterface.Count -eq 1){
        foreach($m in @($pluginInterface[0].Methods|Where-Object Name -in @('ShowExternalWindow','ShowBorderlessWindow','CloseExternalWindow'))){$targetIl+=Convert-IlMethod $m}
    }

    $callerIl=@()
    foreach($type in $allTypes){
        foreach($method in $type.Methods){
            if(-not $method.HasBody){continue}
            $hit=$false
            foreach($instruction in $method.Body.Instructions){
                $operand=$instruction.Operand
                if($operand -is [Mono.Cecil.MethodReference]){
                    $full=[string]$operand.FullName
                    if($full -match 'DynamicDungeons\.MultiWindowSystem\.MultiWindow::(?:ShowWindow|get_IsPlayerWindowShown|set_IsPlayerWindowShown)' -or
                       $full -match 'DynamicDungeons\.MultiWindowSystem\.PluginInterface::ShowBorderlessWindow'){
                        $hit=$true;break
                    }
                }elseif($operand -is [Mono.Cecil.FieldReference]){
                    $full=[string]$operand.FullName
                    if($full -match 'MultiWindow::<IsPlayerWindowShown>k__BackingField' -or
                       $full -match 'DDPlayerPrefs::PlayerScreenIndex'){
                        $hit=$true;break
                    }
                }
            }
            if($hit){$callerIl+=Convert-IlMethod $method}
        }
    }

    $result=[ordered]@{
        Schema=1
        Revision=$env:GITHUB_SHA
        ReadOnly=$true
        AssemblySHA256=(Get-FileHash -LiteralPath $installation.Assembly -Algorithm SHA256).Hash
        InstalledState=$installState
        PlayerWindowDiagnostic=$playerWindow
        PlayerWindowTargetIL=$targetIl
        PlayerWindowCallers=$callerIl
        Candidates=@($rows|Sort-Object Type|Select-Object -First 200)
    }
    $result|ConvertTo-Json -Depth 8|Set-Content -LiteralPath $OutputPath -Encoding UTF8
}finally{$module.Dispose()}
