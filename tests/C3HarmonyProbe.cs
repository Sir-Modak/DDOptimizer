using System;
using System.Linq;
using System.Reflection;
using System.Runtime.CompilerServices;
using HarmonyLib;

// Minimal reproduction of the existing C3Fixture lifecycle tail.
// No DDOptimizer or game code is loaded or invoked.
public static class C3HarmonyProbe
{
    public static class Lifecycle
    {
        [MethodImpl(MethodImplOptions.NoInlining)] public static int Value() { return 1; }
        public static void Postfix(ref int __result) { __result++; }
    }
    static void Error(string stage, Exception ex)
    {
        Console.WriteLine("ERROR " + stage + " " + ex.GetType().FullName);
        for (Exception e=ex; e!=null; e=e.InnerException)
        {
            Console.WriteLine("TYPE " + e.GetType().FullName);
            var frames=new System.Diagnostics.StackTrace(e,false).GetFrames();
            if(frames!=null) foreach(var f in frames.Take(16))
            {
                var m=f.GetMethod();
                Console.WriteLine("FRAME "+(m.DeclaringType==null?"unknown":m.DeclaringType.FullName)+"."+m.Name);
            }
        }
    }
    public static int Main()
    {
        Console.WriteLine("CLR "+Environment.Version);
        Console.WriteLine("HARMONY "+typeof(Harmony).Assembly.GetName().Version);
        Harmony h=null;
        string stage="construct";
        bool passed=false;
        try
        {
            h=new Harmony("org.ddoptimizer.fixture.c3");
            Console.WriteLine("PASS construct");
            stage="patch";
            var t=typeof(Lifecycle).GetMethod("Value");
            h.Patch(t,postfix:new HarmonyMethod(typeof(Lifecycle).GetMethod("Postfix")));
            Console.WriteLine("PASS patch");
            stage="owner";
            var info=Harmony.GetPatchInfo(t);
            if(info==null||!info.Owners.Contains(h.Id))throw new InvalidOperationException();
            Console.WriteLine("PASS owner");
            stage="invoke";
            if(Lifecycle.Value()!=2)throw new InvalidOperationException();
            Console.WriteLine("PASS invoke");
            passed=true;
        }
        catch(Exception e){Error(stage,e);}
        if(h!=null)
        {
            try
            {
                h.UnpatchSelf();
                Console.WriteLine("PASS unpatch");
                if(Lifecycle.Value()!=1)throw new InvalidOperationException();
                Console.WriteLine("PASS restored");
            }
            catch(Exception e){Error("unpatch",e);passed=false;}
        }
        return passed?0:1;
    }
}
