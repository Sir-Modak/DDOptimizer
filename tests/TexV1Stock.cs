using System;
using System.IO;
using System.Text;
using System.Collections.Generic;
using System.Linq;
using System.Security.Cryptography;
using System.Drawing;
using System.Drawing.Imaging;

// Minimal read-only parser for local Steam depot manifests. No Steam account,
// network, depot keys, downloads, or extraction. Wire fields as documented by
// SteamTracking/Protobufs steam/content_manifest.proto; section tags as in
// SteamKit DepotManifest.cs. Manifest is tied to installed depot/GID by caller.
internal static class TexV1Stock
{
    sealed class Field { public int Id,Wire; public ulong Number; public byte[] Bytes; }
    sealed class Entry { public ulong Size; public byte[] NameHash,Content; public string Name; public ulong Flags; public bool Link; }
    sealed class Depot { public string Id,Gid,Hash; public bool Encrypted; public List<Entry> Entries=new List<Entry>(); }
    sealed class Candidate { public string Path,Role,Sha,Proof; public long Bytes; public int W,H; }
    static string Hex(byte[] x){return BitConverter.ToString(x).Replace("-","");}
    static string Sha(string p,bool old){using(HashAlgorithm h=old?(HashAlgorithm)SHA1.Create():SHA256.Create())using(var f=File.OpenRead(p))return Hex(h.ComputeHash(f));}
    static string NameHash(string s){using(var h=SHA1.Create())return Hex(h.ComputeHash(Encoding.UTF8.GetBytes(s.Replace('/','\\').ToLowerInvariant())));}
    static ulong Var(byte[] b,ref int p){ulong n=0;for(int s=0;s<64;s+=7){if(p>=b.Length)throw new InvalidDataException();byte v=b[p++];if(s==63&&v>1)throw new InvalidDataException();n|=(ulong)(v&127)<<s;if((v&128)==0)return n;}throw new InvalidDataException();}
    static List<Field> Fields(byte[] b)
    {
        var list=new List<Field>();int p=0;
        while(p<b.Length){
            ulong tag=Var(b,ref p);var f=new Field{Id=(int)(tag>>3),Wire=(int)(tag&7)};
            if(f.Id<1)throw new InvalidDataException();
            if(f.Wire==0)f.Number=Var(b,ref p);
            else if(f.Wire==2){ulong n=Var(b,ref p);if(n>(ulong)(b.Length-p))throw new InvalidDataException();f.Bytes=new byte[(int)n];Buffer.BlockCopy(b,p,f.Bytes,0,(int)n);p+=(int)n;}
            else if(f.Wire==1||f.Wire==5){p+=f.Wire==1?8:4;if(p>b.Length)throw new InvalidDataException();}
            else throw new InvalidDataException();
            list.Add(f);
        }return list;
    }
    static Field One(List<Field> f,int id,int wire,bool required)
    {var a=f.Where(x=>x.Id==id).ToArray();if(a.Length>1||(a.Length==1&&a[0].Wire!=wire)||(required&&a.Length!=1))throw new InvalidDataException();return a.FirstOrDefault();}
    static ulong Num(List<Field> f,int id,bool required){var x=One(f,id,0,required);return x==null?0:x.Number;}
    static byte[] Bytes(List<Field> f,int id,bool required){var x=One(f,id,2,required);return x==null?null:x.Bytes;}
    static string Str(List<Field> f,int id){var x=Bytes(f,id,false);return x==null?"":new UTF8Encoding(false,true).GetString(x);}
    static Depot ReadV4(BinaryReader br,Depot d)
    {
        if(br.ReadUInt32()!=4||br.ReadUInt32().ToString()!=d.Id||br.ReadUInt64().ToString()!=d.Gid)throw new InvalidDataException("v4-identity");
        br.ReadUInt32();d.Encrypted=br.ReadUInt32()!=0;
        br.ReadUInt64();br.ReadUInt64();br.ReadUInt32();
        uint count=br.ReadUInt32(),length=br.ReadUInt32();
        br.ReadUInt32();br.ReadUInt32();br.ReadUInt32();
        long end=br.BaseStream.Position+length;
        if(end+4!=br.BaseStream.Length||count>100000)throw new InvalidDataException("v4-length");
        while(br.BaseStream.Position<end){
            var name=new List<byte>();byte ch;
            while((ch=br.ReadByte())!=0){if(name.Count>4096)throw new InvalidDataException("v4-name");name.Add(ch);}
            var e=new Entry{Name=new UTF8Encoding(false,true).GetString(name.ToArray()),Size=br.ReadUInt64(),Flags=br.ReadUInt32(),Content=br.ReadBytes(20),NameHash=br.ReadBytes(20)};
            uint chunks=br.ReadUInt32();
            long skip=(long)chunks*40;
            if(skip>end-br.BaseStream.Position||e.Content.Length!=20||e.NameHash.Length!=20)throw new InvalidDataException("v4-entry");
            br.BaseStream.Position+=skip;d.Entries.Add(e);
        }
        if(d.Entries.Count!=count||br.BaseStream.Position!=end||br.ReadUInt32()!=0x16349781)throw new InvalidDataException("v4-end");
        return d;
    }
    static Depot Read(string path)
    {
        var d=new Depot();var n=Path.GetFileNameWithoutExtension(path).Split('_');if(n.Length!=2)throw new InvalidDataException();
        d.Id=n[0];d.Gid=n[1];d.Hash=Sha(path,false);
        byte[] payload=null,meta=null,signature=null;
        using(var stream=File.OpenRead(path))using(var br=new BinaryReader(stream)){
            if(stream.Length>8*1024*1024)throw new InvalidDataException();
            uint first=br.ReadUInt32();
            if(first==0x16349781)return ReadV4(br,d);
            stream.Position=0;
            bool ended=false;
            while(stream.Position<stream.Length){
                uint magic=br.ReadUInt32();if(magic==0x32C415AB){ended=true;break;}
                int size=br.ReadInt32();if(size<0||size>stream.Length-stream.Position)throw new InvalidDataException("section-size");
                var data=br.ReadBytes(size);
                if(magic==0x71F617D0&&payload==null)payload=data;
                else if(magic==0x1F4812BE&&meta==null)meta=data;
                else if(magic==0x1B81B817&&signature==null)signature=data;
                else throw new InvalidDataException("section-magic-"+magic.ToString("X8"));
            }
            if(!ended||stream.Position!=stream.Length||payload==null||meta==null||signature==null)throw new InvalidDataException("sections");
        }
        var md=Fields(meta);
        if(Num(md,1,true).ToString()!=d.Id||Num(md,2,true).ToString()!=d.Gid)throw new InvalidDataException();
        d.Encrypted=Num(md,4,false)!=0;
        foreach(var f in Fields(payload)){
            if(f.Id!=1||f.Wire!=2)continue;
            var m=Fields(f.Bytes);
            var e=new Entry{Size=Num(m,2,false),Flags=Num(m,3,false),Name=Str(m,1),NameHash=Bytes(m,4,false),Content=Bytes(m,5,false),Link=Str(m,7)!=""};
            if(e.NameHash!=null&&e.NameHash.Length==20&&e.Content!=null&&e.Content.Length==20)d.Entries.Add(e);
        }return d;
    }
    static bool Safe(string p)
    {
        if((File.GetAttributes(p)&FileAttributes.ReparsePoint)!=0)return false;
        for(var d=new DirectoryInfo(Path.GetDirectoryName(p));d!=null;d=d.Parent)
            if((d.Attributes&FileAttributes.ReparsePoint)!=0)return false;
        return true;
    }
    static IEnumerable<FileInfo> Tree(DirectoryInfo dir)
    {
        if((dir.Attributes&FileAttributes.ReparsePoint)!=0)yield break;
        foreach(var f in dir.EnumerateFiles())if((f.Attributes&FileAttributes.ReparsePoint)==0)yield return f;
        foreach(var d in dir.EnumerateDirectories())foreach(var f in Tree(d))yield return f;
    }
    static bool KnownCategory(string rel,out string role)
    {
        role=null;var parts=rel.Split('\\');if(parts.Length<2)return false;
        if(parts[0]=="Default - Backgrounds")role="background";
        else if(parts[0]=="Default - Modular Dungeon Tiles")role="image-prop";
        else return false;
        string stem=Path.GetFileNameWithoutExtension(rel).ToLowerInvariant();
        return !new[]{"mask","atlas","sheet","anim","normalmap","heightmap"}.Any(x=>stem.Contains(x));
    }
    static void Check(bool v){if(!v)throw new Exception("fixture");}
    static void Fixture()
    {
        var f=Fields(new byte[]{8,150,1,18,2,65,66,29,0,0,0,0});
        Check(Num(f,1,true)==150);Check(Str(f,2)=="AB");Check(f[2].Wire==5);
        bool fail=false;try{Fields(new byte[]{18,4,0});}catch(InvalidDataException){fail=true;}Check(fail);
        Check(NameHash("ABC/DEF")==NameHash("abc\\def"));string role;
        Check(KnownCategory("Default - Backgrounds\\a.jpg",out role)&&role=="background");
        Check(!KnownCategory("Default - Backgrounds\\a_mask.jpg",out role));
        Check(!KnownCategory("Other\\a.jpg",out role));
    }
    public static int Main(string[] args)
    {
        try{
            Fixture();if(args.Length<3)throw new ArgumentException();
            string root=Path.GetFullPath(args[0]);string output=args[1];
            var candidates=new List<Candidate>();int mapped=0,verified=0;var seen=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach(string path in args.Skip(2)){
                var depot=Read(path);string dir=Path.Combine(root,"dlc",depot.Id);if(!Directory.Exists(dir))continue;
                if(!Safe(path)||(new DirectoryInfo(dir).Attributes&FileAttributes.ReparsePoint)!=0)continue;
                var map=depot.Entries.Where(x=>!x.Link&&x.Flags==0&&x.Size>0).GroupBy(x=>Hex(x.NameHash)).ToDictionary(x=>x.Key,x=>x.ToArray());
                foreach(var f in Tree(new DirectoryInfo(dir))){
                    // Examine only metadata until an exact name hash and size match.
                    string ext=f.Extension.ToLowerInvariant();if(ext!=".jpg"&&ext!=".jpeg"&&ext!=".png")continue;
                    string rel=f.FullName.Substring(dir.Length+1);string role;
                    if(!KnownCategory(rel,out role))continue;
                    var keys=new[]{rel,depot.Id+"\\"+rel,"dlc\\"+depot.Id+"\\"+rel}.Select(NameHash).Distinct().ToArray();
                    var matches=keys.Where(k=>map.ContainsKey(k)).SelectMany(k=>map[k]).Where(x=>x.Size==(ulong)f.Length).ToArray();
                    if(matches.Length!=1)continue;
                    var entry=matches[0];
                    if(!depot.Encrypted&&!keys.Contains(NameHash(entry.Name)))continue;
                    mapped++;
                    if(!Safe(f.FullName)||Sha(f.FullName,true)!=Hex(entry.Content))continue;
                    verified++;
                    using(var fs=File.OpenRead(f.FullName))using(var im=Image.FromStream(fs,false,false)){
                        if((ext==".png"&&im.RawFormat.Guid!=ImageFormat.Png.Guid)||(ext!=".png"&&im.RawFormat.Guid!=ImageFormat.Jpeg.Guid))continue;
                        if(Math.Max(im.Width,im.Height)<1024||im.Width>8192||im.Height>8192)continue;
                        if(!seen.Add(f.FullName))continue;
                        candidates.Add(new Candidate{Path=f.FullName,Role=role,Bytes=f.Length,W=im.Width,H=im.Height,Sha=Sha(f.FullName,false),
                            Proof=depot.Id+" "+depot.Gid+" "+depot.Hash+" "+Hex(entry.NameHash)+" "+Hex(entry.Content)});
                    }
                }
            }
            // JPEGs first: native RGB24 is checked again inside Unity. Keep
            // selection bounded, no arbitrary personal content or import.
            var selected=candidates.OrderBy(x=>Path.GetExtension(x.Path).Equals(".png",StringComparison.OrdinalIgnoreCase)?1:0)
                .ThenByDescending(x=>(long)x.W*x.H).ThenBy(x=>x.Path,StringComparer.OrdinalIgnoreCase).Take(12).ToArray();
            var lines=selected.Select((x,i)=>String.Join("\t",new[]{"stock-"+(i+1).ToString("00"),x.Role,"DLC",Convert.ToBase64String(Encoding.UTF8.GetBytes(x.Path)),x.W.ToString(),x.H.ToString(),"0.5","0.5","0",x.Bytes.ToString(),x.Sha,x.Proof}));
            File.WriteAllLines(output,lines,new UTF8Encoding(false));
            Console.WriteLine("TEX_STOCK_RESULT "+mapped+" "+verified+" "+candidates.Count+" "+selected.Length);
            return 0;
        }catch(Exception e){Console.WriteLine("TEX_STOCK_ERROR "+e.GetType().Name+(e is InvalidDataException&&System.Text.RegularExpressions.Regex.IsMatch(e.Message,@"^(v4|section)[a-zA-Z0-9-]*$")?" "+e.Message:""));return 1;}
    }
}