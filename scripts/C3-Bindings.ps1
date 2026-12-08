# Called only by candidate build, from exact pinned game/AVPro and pinned loader.
# Extract raw managed body hashes using the existing PE reader; pin the actual
# x64 native import DLL (not distributed). No original binaries modified.
function New-DDC3Pins($Installation,[string]$Loader,[string]$Destination) {
    . (Join-Path $PSScriptRoot '../tools/source-collector/MethodBody.ps1')
    $game=$Installation.Assembly
    $av=Join-Path (Split-Path -Parent $game) 'AVProVideo.Runtime.dll'
    $gameHash=Get-DDHash $game;$avHash=Get-DDHash $av
    if($gameHash -cne 'A3416F140BE5EEF52E235E877E0D95219189B62C1CE3135D4461BD9D8900FE2A' -or
       $avHash -cne '54BE3F29182EBA34D30D945D71CD39F32AC4233A725F2F2174A1E9F9E1452D23'){throw 'c3-pinned-assembly'}
    [void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes((Join-Path $Loader 'BepInEx/core/Mono.Cecil.dll')))
    $g=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($game);$a=[Mono.Cecil.AssemblyDefinition]::ReadAssembly($av)
    try{
        $scene=@($g.MainModule.GetType('DynamicDungeons.Props.PropVideo').Methods|Where-Object {$_.FullName -ceq 'System.Void DynamicDungeons.Props.PropVideo::BeginOpenMedia()'})
        $backend=@($a.MainModule.GetType('RenderHeads.Media.AVProVideo.WindowsMediaPlayer').Methods|Where-Object {$_.FullName -ceq 'System.Boolean RenderHeads.Media.AVProVideo.WindowsMediaPlayer::OpenMedia(System.String,System.Int64,System.String,RenderHeads.Media.AVProVideo.MediaHints,System.Int32,System.Boolean)'})
        if($scene.Count -ne 1 -or $backend.Count -ne 1){throw 'c3-exact-method'}
        $s=$scene[0];$w=$backend[0]
        if($s.Body.ExceptionHandlers.Count -or $w.Body.ExceptionHandlers.Count -or $s.Body.CodeSize -ne 134 -or $w.Body.CodeSize -ne 497){throw 'c3-body-shape'}
        $sc=@($s.Body.Instructions|Where-Object {$_.Offset -eq 0x7f -and $_.OpCode.Name -ceq 'callvirt'})
        $lc=@($w.Body.Instructions|Where-Object {$_.Offset -eq 0x89 -and $_.OpCode.Name -ceq 'ldfld'})
        $nc=@($w.Body.Instructions|Where-Object {$_.Offset -eq 0xb6 -and $_.OpCode.Name -ceq 'call'})
        if($sc.Count -ne 1 -or $lc.Count -ne 1 -or $nc.Count -ne 1 -or
           $sc[0].Operand.FullName -cne 'System.Boolean RenderHeads.Media.AVProVideo.MediaPlayer::OpenMedia(RenderHeads.Media.AVProVideo.MediaPathType,System.String,System.Boolean)' -or
           $lc[0].Operand.FullName -cne 'System.Boolean RenderHeads.Media.AVProVideo.WindowsMediaPlayer::_useLowLatency' -or
           $nc[0].Operand.FullName -cne 'System.IntPtr RenderHeads.Media.AVProVideo.WindowsMediaPlayer/Native::BeginOpenSource(System.IntPtr,RenderHeads.Media.AVProVideo.Windows/VideoApi,RenderHeads.Media.AVProVideo.Windows/AudioOutput,System.Boolean,System.Boolean,System.Boolean,System.Boolean,System.Boolean,System.Boolean,System.String,System.Int32,System.IntPtr[],System.UInt32,System.Int32,System.String,System.Boolean)'){throw 'c3-callsite'}
        # Resolve the external method in the exact AVPro assembly, not via a
        # default Cecil resolver that might resolve another installation.
        $sceneOpen=@($a.MainModule.GetType('RenderHeads.Media.AVProVideo.MediaPlayer').Methods|Where-Object FullName -ceq $sc[0].Operand.FullName)[0]
        if($sceneOpen.IsVirtual -or $sceneOpen.IsStatic){throw 'c3-scene-open-dispatch'}
        $native=$nc[0].Operand.Resolve()
        if(-not $native.IsPInvokeImpl -or -not $native.IsStatic -or -not $native.PInvokeInfo){throw 'c3-pinvoke'}
        foreach($pair in @(@{Body=$s.Body;Instruction=$sc[0]},@{Body=$w.Body;Instruction=$nc[0]})){
            if(@($pair.Body.Instructions|Where-Object {
                ($_.Operand -is [Mono.Cecil.Cil.Instruction] -and $_.Operand.Offset -eq $pair.Instruction.Offset) -or
                ($_.Operand -is [Mono.Cecil.Cil.Instruction[]] -and @($_.Operand|Where-Object Offset -eq $pair.Instruction.Offset).Count)
            }).Count){throw 'c3-incoming-branch'}
        }
        $import=$native.PInvokeInfo.Module.Name;$entry=$native.PInvokeInfo.EntryPoint
        if($import -cnotmatch '^[A-Za-z0-9_.-]+$' -or $entry -cnotmatch '^[A-Za-z0-9_]+$'){throw 'c3-native-name'}
        $data=Split-Path -Parent (Split-Path -Parent $game)
        $plugins=Join-Path $data 'Plugins';Assert-DDDirectoryTree $plugins
        $name=if($import.EndsWith('.dll',[StringComparison]::OrdinalIgnoreCase)){$import}else{$import+'.dll'}
        $files=@(Get-ChildItem -LiteralPath $plugins -File -Recurse|Where-Object Name -ieq $name)
        $x64=@(foreach($file in $files){
            $f=[IO.File]::OpenRead($file.FullName);$br=[IO.BinaryReader]::new($f)
            try{$f.Position=0x3c;$off=$br.ReadInt32();$f.Position=$off;if($br.ReadUInt32() -eq 0x4550 -and $br.ReadUInt16() -eq 0x8664){$file}}finally{$br.Dispose()}
        })
        if($x64.Count -ne 1){throw 'c3-native-x64-identity'}
        $relative=$x64[0].FullName.Substring($data.Length+1).Replace('\','/')
        if($relative -cnotmatch '^Plugins/(?:[A-Za-z0-9_. -]+/)*[A-Za-z0-9_.-]+\.dll$'){throw 'c3-native-relative-path'}
        $pins=[ordered]@{
            GameSHA256=$gameHash;AVProSHA256=$avHash;NativeSHA256=(Get-DDHash $x64[0].FullName)
            NativeImport=$import;NativeEntry=$entry;NativeRelativePath=$relative
            SceneBodySHA256=(Get-DDMethodBodyHash $game $s.RVA $s.Body.CodeSize);SceneBodySize=$s.Body.CodeSize
            BackendBodySHA256=(Get-DDMethodBodyHash $av $w.RVA $w.Body.CodeSize);BackendBodySize=$w.Body.CodeSize
        }
        # Frozen after first exact-build offline extraction (artifact 16149452337).
        # Future local changes must not silently become newly trusted pins.
        if($pins.NativeSHA256 -cne '9F030822D810FB2C771FE5935A5494F310C32789ECA8C55DB80B51B611CF5464' -or
           $pins.NativeImport -cne 'AVProVideo' -or $pins.NativeEntry -cne 'BeginOpenSource' -or
           $pins.NativeRelativePath -cne 'Plugins/x86_64/AVProVideo.dll' -or
           $pins.SceneBodySHA256 -cne '36E28AA7FA625E91F8CDF0C2D958F8617C5F5BD774BAF29E7C54517E1E79D745' -or
           $pins.BackendBodySHA256 -cne 'FF93EAEF90369AC8B6C3ABCAA8F942E7CB731B3AC4B4A15296320C72D0E9E23F'){throw 'c3-frozen-pin-conflict'}
        $lines=@('internal static class AvProLatencyPins','{')
        foreach($key in $pins.Keys){
            if($pins[$key] -is [int]){$lines+=('    internal const int '+$key+' = '+$pins[$key]+';')}
            else{$lines+=('    internal const string '+$key+' = "'+$pins[$key]+'";')}
        }
        $lines+='}'
        [IO.File]::WriteAllLines($Destination,[string[]]$lines,[Text.UTF8Encoding]::new($false))
        [pscustomobject]@{Pins=$pins;NativeFile=$x64[0].FullName;AVProFile=$av}
    }finally{$g.Dispose();$a.Dispose()}
}
