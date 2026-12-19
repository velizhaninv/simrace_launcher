using System;
using System.IO;
using System.Collections.Generic;
public static class DiskUsage {
 public static long[] Measure(string root){
  long total=0,errors=0;
  var dirs=new Stack<string>();dirs.Push(root);
  while(dirs.Count>0){
   var d=new DirectoryInfo(dirs.Pop());
   try{
    if((d.Attributes & FileAttributes.ReparsePoint)!=0){errors++;continue;}
    foreach(var f in d.EnumerateFileSystemInfos()){
     try{
      if((f.Attributes & FileAttributes.ReparsePoint)!=0){errors++;continue;}
      if(f is DirectoryInfo)dirs.Push(f.FullName);
      else total+=((FileInfo)f).Length;
     }catch(Exception){errors++;}
    }
   }catch(Exception){errors++;}
  }
  return new long[]{total,errors};
 }
}
