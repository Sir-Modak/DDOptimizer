[CmdletBinding()]
param([Parameter(Mandatory)][string]$InputFile,[Parameter(Mandatory)][string]$OutputFile,[Parameter(Mandatory)][string]$Core,[Parameter(Mandatory)][string]$Managed,[ValidateSet('User','Diagnostic')][string]$Mode='User',[ValidateSet('Absent','Off','On')][string]$C4Latency='Absent')
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
. (Join-Path $PSScriptRoot 'UserPreset.ps1')
# BepInEx's actual ConfigFile, not a reimplementation. It has a static CoreConfig
# whose path must be initialized before the first constructor. The isolated
# process uses only its own scratch location and typed reflection arguments.
$code=@'
using System;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Globalization;
public static class DDPresetParser
{
    public static void Read(string core, string scratch, string input, string output, bool diagnostic, bool monitor, int latency)
    {
        string stage = "load";
        try
        {
            Assembly asm = Assembly.LoadFrom(Path.Combine(core, "BepInEx.dll"));
            stage = "scratch-path";
            Type paths = asm.GetType("BepInEx.Paths", true);
            PropertyInfo path = paths.GetProperty("BepInExConfigPath", BindingFlags.Public | BindingFlags.Static);
            MethodInfo setter = path == null ? null : path.GetSetMethod(true);
            if (setter == null) throw new MissingMethodException("BepInExConfigPath");
            setter.Invoke(null, new object[] { Path.Combine(scratch, "BepInEx.cfg") });
            stage = "metadata";
            Type metadataType = asm.GetType("BepInEx.BepInPlugin", true);
            object metadata = Activator.CreateInstance(metadataType, new object[] { "org.ddoptimizer.core", "DD Optimizer", "0.2.0" });
            Type configType = asm.GetType("BepInEx.Configuration.ConfigFile", true);
            ConstructorInfo ctor = configType.GetConstructor(new Type[] { typeof(string), typeof(bool), metadataType });
            MethodInfo bind = configType.GetMethods().Single(m => m.Name == "Bind" && m.IsGenericMethodDefinition &&
                m.GetParameters().Length == 4 && m.GetParameters()[0].ParameterType == typeof(string) &&
                m.GetParameters()[3].ParameterType == typeof(string));
            stage = "constructor";
            string cfgPath = Path.Combine(scratch, "plugin.cfg");
            File.Copy(input, cfgPath, false);
            object cfg = ctor.Invoke(new object[] { cfgPath, false, metadata });
            // Exact original runtime bindings, defaults, descriptions and order.
            object[][] specs = new object[][] {
                new object[] { "General", "Enabled", true, "Enable optimizations.", true },
                new object[] { "Thumbnails", "ExperimentalReleaseCpuCopy", false, "Experimental optimization for validated workloads.", true },
                new object[] { "Thumbnails", "ExperimentalReleasePooledDecoder", false, "Experimental optimization for validated workloads.", true },
                new object[] { "Thumbnails", "ExperimentalDirectAllocation", false, "Experimental optimization for validated workloads.", true },
                new object[] { "Catalog", "ExperimentalDeferredLayout", false, "Experimental optimization for validated workloads.", true },
                new object[] { "Catalog", "ExperimentalLazyVideoThumbnails", false, "Experimental optimization for validated workloads.", true },
                new object[] { "Thumbnails", "MinimumEdgeToReleaseCpuCopy", 512, "Minimum long edge of a video preview eligible for CPU-copy release.", 512 },
                new object[] { "Performance", "MaxFPS", 60, "FPS cap when VSync is off. Set 0 to disable.", 0 },
                new object[] { "Performance", "OverrideVSync", false, "Opt in to replacing VSync with the FPS cap.", false },
                new object[] { "Diagnostics", "Enabled", false, "Write structured local benchmark markers.", diagnostic }
            };
            if (monitor) specs = specs.Concat(new[] { new object[] { "SessionMonitor", "Enabled", true, "Record local prerelease load samples every ten seconds; restart to change.", true } }).ToArray();
            if (latency >= 0) specs = specs.Concat(new[] { new object[] { "Video", "ExperimentalAvProStandardLatency", false, "Experimental AVPro standard latency; verified QA scope only, restart to change.", latency == 1 } }).ToArray();
            foreach (object[] spec in specs)
            {
                stage = "bind-" + (string)spec[1];
                object entry = bind.MakeGenericMethod(spec[2].GetType()).Invoke(cfg, new object[] { spec[0], spec[1], spec[2], spec[3] });
                object actual = entry.GetType().GetProperty("Value").GetValue(entry, null);
                if (!Object.Equals(actual, spec[4])) throw new InvalidDataException("configured-value-not-read");
            }
            stage = "save";
            configType.GetMethod("Save", Type.EmptyTypes).Invoke(cfg, null);
            File.Copy(cfgPath, output, false);
        }
        catch (Exception ex)
        {
            string code = "preset-native-" + stage;
            for (int i=0; ex!=null && i<6; i++,ex=ex.InnerException) code += "-" + ex.GetType().Name;
            throw new InvalidOperationException(code);
        }
    }
}
'@
$work=New-DDWorkDirectory
$stage='unity-hash'
try {
    # Primitive bool/int converters need no Unity objects. Verify the pinned
    # actual assemblies and load only managed metadata in this child process.
    $expected=@{'UnityEngine.CoreModule.dll'='A2FCD98B8E1C9BE221D2B2F3A7089119669D14BA00512A746B27E663EB735467';'UnityEngine.dll'='86B4035060A6B1A05036C94829E7F0F9F020F773A2EDAD514D91F37FB621D433'}
    foreach($name in @('UnityEngine.CoreModule.dll','UnityEngine.dll')) {
        $file=Join-Path $Managed $name
        if ((Get-DDHash $file) -cne $expected[$name]) { throw 'preset-native-unity-hash' }
        $stage='load-'+[IO.Path]::GetFileNameWithoutExtension($name).Replace('.','_')
        [void][Reflection.Assembly]::LoadFrom($file)
    }
    $file=Join-Path $Core 'BepInEx.dll'
    if ((Get-DDHash $file) -cne 'A64AC503266928D4A939821FBA912B0510BA4AF50A9649072F0C408146ABAD63') { throw 'preset-native-parser-hash' }
    $stage='compile-parser'
    Add-Type -TypeDefinition $code -Language CSharp -ErrorAction Stop
    $stage='invoke-parser'
    [DDPresetParser]::Read($Core,$work,$InputFile,$OutputFile,($Mode -eq 'Diagnostic'),$script:DDPresetMonitor, $(if($C4Latency -eq 'Absent'){-1}elseif($C4Latency -eq 'On'){1}else{0}))
    exit 0
} catch {
    $ex=$_.Exception
    $safe=$null
    while($ex) {
        if ($ex.Message -cmatch '^preset-native-[A-Za-z0-9-]+$') {$safe=$ex.Message;break}
        $ex=$ex.InnerException
    }
    if (-not $safe){
        $parts=@('preset-native',$stage)
        $ex=$_.Exception
        for($i=0;$ex -and $i -lt 6;$i++){
            $parts+=@($ex.GetType().Name,('H{0:X8}' -f $ex.HResult))
            if($ex -is [IO.FileNotFoundException] -or $ex -is [IO.FileLoadException]){
                $assemblyName=([string]$ex.FileName -split ',')[0]
                if($assemblyName -cmatch '^(?:UnityEngine(?:\.[A-Za-z0-9]+)*|netstandard|mscorlib|System(?:\.[A-Za-z0-9]+)*|BepInEx|0Harmony)(?:\.dll)?$'){$parts+=@($assemblyName.Replace('.','_'))}
            }
            $ex=$ex.InnerException
        }
        $safe=$parts -join '-'
    }
    Write-Output $safe.Substring(0,[math]::Min(240,$safe.Length))
    exit 1
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
