using System;
using System.IO;
using System.Collections.Generic;

// Shared, deterministic eligibility/identity rules. Does not load Unity or any user file.
internal static class TexV1Policy
{
    internal static bool ShouldRelease(string mode){return mode=="group-apply";}
    internal static bool Eligible(bool armed, bool trusted, bool ordinary, bool rgb24, bool readable,
        bool packed, bool streaming, bool fullRect, int width, int height, int mipCount, string path)
    {
        if (!armed || !trusted || !ordinary || !rgb24 || !readable || packed || streaming ||
            !fullRect || width <= 0 || height <= 0 || Math.Max(width,height)<1024 || mipCount<1 ||
            String.IsNullOrEmpty(path)) return false;
        string ext=Path.GetExtension(path);
        return String.Equals(ext,".jpg",StringComparison.OrdinalIgnoreCase) ||
            String.Equals(ext,".jpeg",StringComparison.OrdinalIgnoreCase) ||
            String.Equals(ext,".png",StringComparison.OrdinalIgnoreCase);
    }
    internal static long Payload(int width,int height,int mipCount)
    {
        if(width<1||height<1||mipCount<1||mipCount>32)throw new ArgumentOutOfRangeException();
        long bytes=0;
        checked {
            for(int i=0;i<mipCount;i++){
                bytes+=(long)width*height*3;
                if(width==1 && height==1 && i+1<mipCount)throw new ArgumentOutOfRangeException();
                width=Math.Max(1,width/2);height=Math.Max(1,height/2);
            }
        }
        return bytes;
    }
    internal static bool Same(object expected,object actual) {return expected!=null && Object.ReferenceEquals(expected,actual);}
    // Native cache may repeat one owner under multiple tags; CLR identity,
    // not Equals/GetInstanceID, determines the number of owners.
    internal static T[] UniqueReferences<T>(IEnumerable<T> values) where T:class
    {
        var unique=new List<T>();
        foreach(var value in values){
            if(value!=null && !unique.Exists(x=>Object.ReferenceEquals(x,value)))unique.Add(value);
        }
        return unique.ToArray();
    }
    // Native publication and memory quiescence are separate gates.
    internal static int StableRun(int previous,bool unchanged,bool qualified)
    {return unchanged&&qualified?previous+1:0;}
    // Control both observable focus states independently; a disagreement is
    // a separate stratum, not proof of OS focus or a reason to force focus.
    internal static bool SameFocus(bool stable,bool unity,int native,bool expectedUnity,int expectedNative)
    {return stable&&(native==0||native==1)&&unity==expectedUnity&&native==expectedNative;}
    internal static bool QuietSample(bool manifestSame,bool focusSame,long pending,long importsPending)
    {return manifestSame&&focusSame&&pending==0&&importsPending==0;}
    internal static bool Take(HashSet<int> seen,int id){return id!=0 && seen.Add(id);}
}
internal static class TexV1PolicyFixture
{
    private static int n;
    private static void Check(bool v){if(!v)throw new Exception("fixture-"+n);n++;}
    public static int Main()
    {
        Check(TexV1Policy.Eligible(true,true,true,true,true,false,false,true,7680,4320,1,"a.JPG"));
        Check(TexV1Policy.Eligible(true,true,true,true,true,false,false,true,1024,1,1,"a.jpeg"));
        Check(!TexV1Policy.Eligible(false,true,true,true,true,false,false,true,1024,1024,1,"a.png"));
        Check(!TexV1Policy.Eligible(true,false,true,true,true,false,false,true,1024,1024,1,"a.png"));
        Check(!TexV1Policy.Eligible(true,true,false,true,true,false,false,true,1024,1024,1,"a.png"));
        Check(!TexV1Policy.Eligible(true,true,true,false,true,false,false,true,1024,1024,1,"a.png"));
        Check(!TexV1Policy.Eligible(true,true,true,true,false,false,false,true,1024,1024,1,"a.png"));
        Check(!TexV1Policy.Eligible(true,true,true,true,true,true,false,true,1024,1024,1,"a.png"));
        Check(!TexV1Policy.Eligible(true,true,true,true,true,false,true,true,1024,1024,1,"a.png"));
        Check(!TexV1Policy.Eligible(true,true,true,true,true,false,false,false,1024,1024,1,"a.png"));
        Check(!TexV1Policy.Eligible(true,true,true,true,true,false,false,true,1023,1023,1,"a.png"));
        Check(!TexV1Policy.Eligible(true,true,true,true,true,false,false,true,1024,1024,1,"a.webp"));
        Check(!TexV1Policy.Eligible(true,true,true,true,true,false,false,true,1024,1024,0,"a.png"));
        Check(TexV1Policy.Payload(7680,4320,1)==99532800);
        Check(TexV1Policy.Payload(4,2,3)==33);
        bool invalid=false;try{TexV1Policy.Payload(1,1,2);}catch(ArgumentOutOfRangeException){invalid=true;}Check(invalid);
        object a=new object(),b=new object();Check(TexV1Policy.Same(a,a));Check(!TexV1Policy.Same(a,b));Check(!TexV1Policy.Same(null,null));
        var seen=new HashSet<int>();Check(TexV1Policy.Take(seen,1));Check(!TexV1Policy.Take(seen,1));Check(!TexV1Policy.Take(seen,0));
        Check(TexV1Policy.ShouldRelease("group-apply"));Check(!TexV1Policy.ShouldRelease("control"));Check(!TexV1Policy.ShouldRelease(null));Check(!TexV1Policy.ShouldRelease("tex-v1-apply"));
        object first=new object(),second=new object();
        Check(TexV1Policy.UniqueReferences(new[]{first,first}).Length==1);
        Check(TexV1Policy.UniqueReferences(new[]{first,second}).Length==2);
        var equal1=new string(new[]{'x'});var equal2=new string(new[]{'x'});
        Check(TexV1Policy.UniqueReferences(new[]{equal1,equal2}).Length==2);
        Check(Object.ReferenceEquals(TexV1Policy.UniqueReferences(new[]{first,first,second})[0],first));
        Check(TexV1Policy.UniqueReferences(new object[0]).Length==0);
        Check(TexV1Policy.StableRun(2,true,true)==3);
        Check(TexV1Policy.StableRun(2,false,true)==0);
        Check(TexV1Policy.StableRun(2,true,false)==0);
        Check(TexV1Policy.QuietSample(true,true,0,0));
        Check(!TexV1Policy.QuietSample(false,true,0,0));
        Check(!TexV1Policy.QuietSample(true,false,0,0));
        Check(!TexV1Policy.QuietSample(true,true,1,0));
        Check(!TexV1Policy.QuietSample(true,true,0,1));
        Check(TexV1Policy.SameFocus(true,true,1,true,1));
        Check(TexV1Policy.SameFocus(true,false,0,false,0));
        Check(TexV1Policy.SameFocus(true,true,0,true,0));
        Check(!TexV1Policy.SameFocus(false,true,0,true,0));
        Check(!TexV1Policy.SameFocus(true,true,0,false,0));
        Check(!TexV1Policy.SameFocus(true,true,0,true,1));
        Console.WriteLine("TEX_POLICY_PASS "+n);
        return 0;
    }
}
