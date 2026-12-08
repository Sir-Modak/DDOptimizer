[CmdletBinding()]
param([string]$Core,[string]$Managed,[string]$Scratch)
$ErrorActionPreference='Stop'
[void][IO.Directory]::CreateDirectory($Scratch)
# Same actual parser technique as Test-PresetParser.ps1; no production files.
foreach($n in @('UnityEngine.CoreModule.dll','UnityEngine.dll')){[void][Reflection.Assembly]::LoadFrom((Join-Path $Managed $n))}
[void][Reflection.Assembly]::LoadFrom((Join-Path $Core 'BepInEx.dll'))
Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Linq;
using System.Reflection;
public static class C3ConfigFixture {
    public static void Run(string core,string scratch){
        var a=Assembly.LoadFrom(Path.Combine(core,"BepInEx.dll"));
        a.GetType("BepInEx.Paths",true).GetProperty("BepInExConfigPath",BindingFlags.Public|BindingFlags.Static).GetSetMethod(true).Invoke(null,new object[]{Path.Combine(scratch,"BepInEx.cfg")});
        var meta=a.GetType("BepInEx.BepInPlugin",true);
        var metadata=Activator.CreateInstance(meta,new object[]{"org.ddoptimizer.core","DD Optimizer","0.2.0"});
        var type=a.GetType("BepInEx.Configuration.ConfigFile",true);
        var ctor=type.GetConstructor(new[]{typeof(string),typeof(bool),meta});
        var bind=type.GetMethods().Single(m=>m.Name=="Bind"&&m.IsGenericMethodDefinition&&m.GetParameters().Length==4&&m.GetParameters()[0].ParameterType==typeof(string)&&m.GetParameters()[3].ParameterType==typeof(string)).MakeGenericMethod(typeof(bool));
        for(int i=0;i<3;i++){
            string f=Path.Combine(scratch,"case-"+i+".cfg");
            File.WriteAllText(f,i==0?"[General]\nEnabled = true\n":"[General]\nEnabled = true\n[Video]\nExperimentalAvProStandardLatency = "+(i==1?"true":"false")+"\n");
            var config=ctor.Invoke(new object[]{f,false,metadata});
            var old=bind.Invoke(config,new object[]{"General","Enabled",true,"Enable optimizations."});
            var entry=bind.Invoke(config,new object[]{"Video","ExperimentalAvProStandardLatency",false,"Experimental AVPro standard latency; verified QA scope only, restart to change."});
            if(!(bool)old.GetType().GetProperty("Value").GetValue(old,null)||(bool)entry.GetType().GetProperty("Value").GetValue(entry,null)!=(i==1))throw new InvalidDataException("c3-config-value");
            type.GetMethod("Save",Type.EmptyTypes).Invoke(config,null);
            var text=File.ReadAllText(f);
            if(!text.Contains("Enabled = true")||!text.Contains("ExperimentalAvProStandardLatency = "+(i==1?"true":"false")))throw new InvalidDataException("c3-config-serialization");
        }
    }
}
'@ -ErrorAction Stop
[C3ConfigFixture]::Run($Core,$Scratch)
