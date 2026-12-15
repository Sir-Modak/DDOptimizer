using System;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

// Frozen stock identities, depot 1695440. stock-01 is a negative control, never eligible.
internal static class StaticTexturePolicy
{
    internal sealed class Stock
    {
        internal readonly string Id, Extension, NameHash, Hash;
        internal readonly int Width, Height, Mips;
        internal readonly long Length;
        internal Stock(string id,int w,int h,int m,long len,string ext,string nameHash,string hash)
        {Id=id;Width=w;Height=h;Mips=m;Length=len;Extension=ext;NameHash=nameHash;Hash=hash;}
    }
    internal static readonly Stock[] Allowed = {
        new Stock("stock-01",7680,4320,13,982912,".jpg","E2DD30A8B61FD031887333FE7CBBCBDD09A7EB22","A4DF4C0CDB54E01D9A33B15661BF8061EB20C3FD17BC3D25C9E3DCDB2DD3011B"),
        new Stock("stock-02",4048,2272,12,4301733,".jpeg","B89BF3B3D3904C47D60F8AD9F7DB641E9693F535","424E97C31E7BB9706B4837FE29361E271D7FB78FC5C4E75E041F3869C9DBC016"),
        new Stock("stock-03",3840,2160,12,4011849,".jpg","E66F4BC0E6FE652F8A12ABD67E8EFB4B0C3FECBD","F5E8841DBE9124BD742A1D2799C685C18F7FD7D34006DB4C20AA6A32797D8D8E"),
        new Stock("stock-04",3840,2160,12,5234648,".jpg","453953584DDE3D5DE888255CEEEBEB0A82617C15","FD482FF043A33162405F9BDD157ACBF796F2608EFBCDA32C4B61EF26FD7148A7"),
        new Stock("stock-05",3840,2160,12,9110711,".jpg","17151B21A202EB9431656A9B605C5DEC6ED82979","B26265CE1656317956D25242597D5DF19EAB27638A20ED196C064BA655512650"),
        new Stock("stock-06",3840,2160,12,5029827,".jpeg","B1BCFB3EC1A572EF03A4D64833E64FC389457662","55E82E95E7F64F6962134FCFC236E8F19C815CCD17B3052618F74E9D7733D6D5"),
        new Stock("stock-07",3840,2160,12,1824840,".jpg","BA5CD46A26C8AF2077422211608587C0733E6F86","8B95D469B62157880830F9D3629D944CED493CE81C440EC5973521D349F897C5"),
        new Stock("stock-08",3840,2160,12,6100414,".jpg","F36337DF9CEB4A872B2F0FED9E613F78D46BEB61","A269D97C01DAFBBEF3F23D42C434EA060443FCA39A7ACF6749C9EDF375CE85EB")
    };
    // Exclude the source at first publication, irrespective of later native owners.
    internal static bool InScope(Stock stock){return stock!=null&&stock.Id!="stock-01";}
    private static string NameHash(string s)
    {using(var sha=SHA1.Create())return BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(s.ToLowerInvariant()))).Replace("-","");}
    internal static Stock Match(string root,string path,int width,int height,int mips)
    {
        if(String.IsNullOrEmpty(root)||String.IsNullOrEmpty(path)||!Path.IsPathRooted(path))return null;
        var full=Path.GetFullPath(path);var prefix=Path.Combine(root,"dlc","1695440","Default - Backgrounds")+Path.DirectorySeparatorChar;
        if(!full.StartsWith(prefix,StringComparison.OrdinalIgnoreCase))return null;
        string name=full.Substring(prefix.Length);
        if(name.Length==0||name.IndexOfAny(new[]{'\\','/',':'})>=0)return null;
        string ext=Path.GetExtension(name);var possible=Allowed.Where(x=>InScope(x)&&x.Width==width&&x.Height==height&&x.Mips==mips&&String.Equals(x.Extension,ext,StringComparison.OrdinalIgnoreCase)).ToArray();
        if(possible.Length==0)return null;
        string rel="Default - Backgrounds\\"+name;
        var hashes=new[]{NameHash(rel),NameHash("1695440\\"+rel),NameHash("dlc\\1695440\\"+rel)};
        return possible.SingleOrDefault(x=>hashes.Contains(x.NameHash));
    }
    internal static bool Eligible(bool enabled,bool ordinary,bool readable,bool rgb,bool packed,bool streaming,bool fullRect,bool same,bool alias,bool alpha)
    {return enabled&&ordinary&&readable&&rgb&&!packed&&!streaming&&fullRect&&same&&!alias&&!alpha;}
    // Identical cache references under multiple tags are safe. Distinct
    // owners of one stock path are unsafe even with different Texture2D.
    internal static bool DifferentOwnerSameSource(object candidate,string source,object other,string otherPath)
    {
        return !Object.ReferenceEquals(candidate,other) &&
            !String.IsNullOrEmpty(source) && !String.IsNullOrEmpty(otherPath) &&
            String.Equals(Path.GetFullPath(source),Path.GetFullPath(otherPath),StringComparison.OrdinalIgnoreCase);
    }
    internal static bool Stamp(long length,long write,long creation,Stock stock,long native)
    {return stock!=null&&length==stock.Length&&native==Math.Max(write,creation);}
}
