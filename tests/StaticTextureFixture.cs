using System;
using System.IO;
using System.Linq;
using System.Text;
internal static class StaticTextureFixture
{
 static int n;
 static void Check(bool v){if(!v)throw new Exception("fixture-"+n);n++;}
 public static int Main(string[] args)
 {
  var rows=File.ReadAllLines(args[0]);string root=args[1];
  Check(rows.Length==8);Check(StaticTexturePolicy.Allowed.Length==8);Check(StaticTexturePolicy.Allowed.Select(x=>x.Hash).Distinct().Count()==8);
  Check(StaticTexturePolicy.Allowed.Count(StaticTexturePolicy.InScope)==7);
  Check(!StaticTexturePolicy.InScope(StaticTexturePolicy.Allowed.Single(x=>x.Id=="stock-01")));
  foreach(var line in rows){
    var a=line.Split('\t');string p=Encoding.UTF8.GetString(Convert.FromBase64String(a[3]));
    var s=StaticTexturePolicy.Allowed.Single(x=>x.Id==a[0]);
    Check(StaticTexturePolicy.Match(root,p,s.Width,s.Height,s.Mips)==(s.Id=="stock-01"?null:s));
    Check(s.Hash==a[10]&&s.Length==long.Parse(a[9])&&s.Width==int.Parse(a[4])&&s.Height==int.Parse(a[5]));
    Check(StaticTexturePolicy.Match(root,p,s.Width,s.Height,s.Mips-1)==null);
    Check(StaticTexturePolicy.Match(root,Path.Combine(root,"Assets",Path.GetFileName(p)),s.Width,s.Height,s.Mips)==null);
    Check(StaticTexturePolicy.Match(root,Path.ChangeExtension(p,"webp"),s.Width,s.Height,s.Mips)==null);
    Check(StaticTexturePolicy.Stamp(s.Length,10,20,s,20));
    Check(!StaticTexturePolicy.Stamp(s.Length+1,10,20,s,20));
    Check(!StaticTexturePolicy.Stamp(s.Length,10,20,s,10));
  }
  Check(StaticTexturePolicy.Eligible(true,true,true,true,false,false,true,true,false,false));
  Check(!StaticTexturePolicy.Eligible(false,true,true,true,false,false,true,true,false,false));
  Check(!StaticTexturePolicy.Eligible(true,false,true,true,false,false,true,true,false,false));
  Check(!StaticTexturePolicy.Eligible(true,true,false,true,false,false,true,true,false,false));
  Check(!StaticTexturePolicy.Eligible(true,true,true,false,false,false,true,true,false,false));
  Check(!StaticTexturePolicy.Eligible(true,true,true,true,true,false,true,true,false,false));
  Check(!StaticTexturePolicy.Eligible(true,true,true,true,false,true,true,true,false,false));
  Check(!StaticTexturePolicy.Eligible(true,true,true,true,false,false,false,true,false,false));
  Check(!StaticTexturePolicy.Eligible(true,true,true,true,false,false,true,false,false,false));
  Check(!StaticTexturePolicy.Eligible(true,true,true,true,false,false,true,true,true,false));
  Check(!StaticTexturePolicy.Eligible(true,true,true,true,false,false,true,true,false,true));
  object original=new object(),distinct=new object();
   string stockPath=Path.Combine(root,"dlc","1695440","Default - Backgrounds","stock.jpg");
   Check(!StaticTexturePolicy.DifferentOwnerSameSource(original,stockPath,original,stockPath));
   Check(StaticTexturePolicy.DifferentOwnerSameSource(original,stockPath,distinct,stockPath));
   Check(StaticTexturePolicy.DifferentOwnerSameSource(original,stockPath,distinct,stockPath.ToUpperInvariant()));
   Check(!StaticTexturePolicy.DifferentOwnerSameSource(original,stockPath,distinct,Path.Combine(root,"different.jpg")));
   Check(!StaticTexturePolicy.DifferentOwnerSameSource(original,null,distinct,stockPath));
   Check(!StaticTexturePolicy.DifferentOwnerSameSource(original,stockPath,distinct,null));
   Console.WriteLine("TEX_PRODUCT_FIXTURE_PASS "+n);return 0;
 }
}
