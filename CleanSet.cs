using System;
using System.IO;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
public sealed class CleanSet {
 public string Title,Root,Mask;
 public long Bytes,Count,Skipped;
 private class Entry {public string Name; public long Size,Stamp;}
 private List<Entry> files=new List<Entry>();
 [StructLayout(LayoutKind.Sequential,Pack=8)]
 private struct BinInfo {public int Size; public long Bytes,Count;}
 [DllImport("shell32.dll",CharSet=CharSet.Unicode)]
 private static extern int SHQueryRecycleBinW(string drive,ref BinInfo info);
 [DllImport("shell32.dll",CharSet=CharSet.Unicode)]
 private static extern int SHEmptyRecycleBinW(IntPtr window,string drive,uint flags);
 public CleanSet(string title,string root,string mask){
  Title=title;Root=Path.GetFullPath(root);Mask=mask;
 }
 private BinInfo Bin(){
  var v=new BinInfo();v.Size=Marshal.SizeOf(v);
  int hr=SHQueryRecycleBinW(Root,ref v);if(hr!=0)throw new IOException(hr.ToString());
  return v;
 }
 private bool Safe(DirectoryInfo dir){
  for(;dir!=null;dir=dir.Parent)
   if(!dir.Exists || (dir.Attributes & FileAttributes.ReparsePoint)!=0)return false;
  return true;
 }
 private bool Eligible(FileInfo f){
  if((f.Attributes & (FileAttributes.ReparsePoint|FileAttributes.ReadOnly|FileAttributes.System|FileAttributes.Offline))!=0)return false;
  if(Mask=="temp")return f.LastWriteTimeUtc<DateTime.UtcNow.AddDays(-1) && f.CreationTimeUtc<DateTime.UtcNow.AddDays(-1);
  if(Mask=="cache")return true;
  if(Mask=="cr")return f.Name=="cr" && String.Equals(f.DirectoryName,Root,StringComparison.OrdinalIgnoreCase);
  return String.Equals(f.Extension,Mask,StringComparison.OrdinalIgnoreCase);
 }
 public void Scan(){
  files.Clear();Bytes=Count=Skipped=0;
  try{
   if(Mask=="bin"){var v=Bin();Bytes=v.Bytes;Count=v.Count;return;}
   if(!Directory.Exists(Root))return;
   var dirs=new Stack<DirectoryInfo>();dirs.Push(new DirectoryInfo(Root));
   while(dirs.Count>0){
    var d=dirs.Pop();
    try{
     if(!Safe(d)){Skipped++;continue;}
     foreach(var x in d.EnumerateFileSystemInfos()){
      try{
       if((x.Attributes & FileAttributes.ReparsePoint)!=0){Skipped++;continue;}
       if(x is DirectoryInfo){dirs.Push((DirectoryInfo)x);continue;}
       var f=(FileInfo)x;
       if(!Eligible(f))continue;
       files.Add(new Entry{Name=f.FullName,Size=f.Length,Stamp=f.LastWriteTimeUtc.Ticks});
       Bytes+=f.Length;Count++;
      }catch(Exception){Skipped++;}
     }
    }catch(Exception){Skipped++;}
   }
  }catch(Exception){Skipped++;}
 }
 private void Apply(long[] result){
  if(Mask=="bin"){
   try{
    var v=Bin();
    if(v.Count!=Count || v.Bytes!=Bytes || SHEmptyRecycleBinW(IntPtr.Zero,Root,7)!=0){result[2]+=Count;return;}
    v=Bin();result[0]+=Math.Max(0,Count-v.Count);result[1]+=Math.Max(0,Bytes-v.Bytes);result[2]+=v.Count;
   }catch(Exception){result[2]+=Count;}
   return;
  }
  foreach(var e in files){
   try{
    var f=new FileInfo(e.Name);
    if(!Safe(f.Directory)||!f.Exists||!Eligible(f)||f.Length!=e.Size||f.LastWriteTimeUtc.Ticks!=e.Stamp){result[2]++;continue;}
    using(var h=f.Open(FileMode.Open,FileAccess.Read,FileShare.None)){}
    f.Delete();result[0]++;result[1]+=e.Size;
   }catch(Exception){result[2]++;}
  }
 }
 public static Task<long[]> Run(CleanSet[] items,bool remove){
  return Task.Run<long[]>(delegate(){
   long[] result=new long[3];
   foreach(var item in items){if(remove)item.Apply(result);else item.Scan();}
   return result;
  });
 }
}

