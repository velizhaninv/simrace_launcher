using System;
using System.IO;
using System.IO.Compression;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;
using System.Linq;
public sealed class ClubHud {
 class Rule {
  public string section,key,kind;
  public Rule(string s,string k,string t){section=s;key=k;kind=t;}
  public string Id {get{return section+"|"+key;}}
 }
 readonly List<Rule> rules=new List<Rule>();
 public ClubHud(string schema,string id){
  foreach(string l in File.ReadAllLines(schema)){
   var p=l.Split('|'); if(p[0]!=id)continue;
   for(int i=0;i<((p[3]=="layout"||p[3]=="rect")?4:1);i++){
    string s=p[1].Replace("DESK_0_","DESK_"+i+"_").Replace("POS_SIZE_0","POS_SIZE_"+i);
    foreach(var key in p[2].Split(','))rules.Add(new Rule(s,key,p[3]));
   }
  }
  if(rules.Count==0)throw new FormatException(id);
 }
 const string num=@"-?\d{1,9}(?:\.\d{1,18})?";
 static bool ListType(Rule r){return r.kind=="apps"||r.kind=="bar";}
 static bool Owned(Rule r,string value){
  string pattern=r.kind=="apps"?@"^(APEX-HUD|CMRT-Essential-HUD|comfy_map|comfy_shifter|GT7HUD|Unbound|Radar|RewindHUD)$":@"^(Unbound|Audio|Chat|GT7 [\w ]+|Rewind [\w ]+|WMMT [\w ]+|CMRT [\w ]+|comfy (map|shifter)|D (Tachometer|Turbo|Map|Lap Time|Driver|Records)|water_cup|WMPS3 HUD [\w ]+|Session Laps|Radar|Settings APEX HUD|ShiftLight)$";
  return Regex.IsMatch(value,pattern,RegexOptions.IgnoreCase);
 }
 static void Validate(Rule r,string value){
  if(value=="~")return;
  string pat=num;
  switch(r.kind){
   case "apps":case "bar":
    if(value.Length>1800 || value.Split(',').Any(k=>k!=""&&!Owned(r,k)))throw new FormatException(r.Id);
    return;
   case "desktop":pat="[0-3]";break;
   case "layout":pat=r.key=="SCALE"?@"\d{1,2}(?:\.\d{1,6})?":r.key.StartsWith("POS")?@"-?\d{1,6}":"[01]";break;
   case "rect":pat=@"-?\d{1,6},-?\d{1,6},\d{1,6},\d{1,6},\d{1,3}";break;
   case "num":pat=num+"(?:,"+num+"){0,3}";break;
   case "bool":pat="(?i:true|false)";break;
   case "word":pat=@"[\w .-]{1,60}";break;
   case "colors":
    pat=@"'\{(?:\s*(?:teleport_available|friend|map|you|teleport_unavailable|turn_signals|player) = \{ color = rgbm\([0-9., ]+\)(?:, size = [0-9.]+)? \},?){1,7}\s*\}'";break;
  }
  if(value.Length>2048||!Regex.IsMatch(value,@"\A(?:"+pat+@")\z"))throw new FormatException(r.Id+" invalid HUD value");
 }
 class Line {public int index;public string prefix,value;public int count;}
 static Dictionary<string,Line> Parse(List<string> lines,Dictionary<string,int> ends){
  var map=new Dictionary<string,Line>(StringComparer.OrdinalIgnoreCase);
  var section="";
  for(int i=0;i<lines.Count;i++){
   string t=lines[i].Trim();
   if(t.StartsWith("[")&&t.EndsWith("]")){
    ends[section]=i;section=t.Substring(1,t.Length-2);
    if(ends.ContainsKey(section))throw new FormatException(section);
    continue;
   }
   int eq=lines[i].IndexOf('=');
   if(eq<1||t.StartsWith(";")||t.StartsWith("#"))continue;
   string key=section+"|"+lines[i].Substring(0,eq).Trim();
   int pos=eq+1;while(pos<lines[i].Length&&Char.IsWhiteSpace(lines[i][pos]))pos++;
   var entry=new Line{index=i,prefix=lines[i].Substring(0,pos),value=lines[i].Substring(pos).Trim(),count=1};
   if(key=="STRING|3432699721679552866"&&entry.value=="'{"){
    while(++i<lines.Count){entry.count++;entry.value+="\n"+lines[i];if(lines[i].Trim()=="}'")break;}
    if(i>=lines.Count)throw new FormatException(key);
   }
   if(map.ContainsKey(key))map[key]=null;else map[key]=entry;
  }
  ends[section]=lines.Count>0 && lines[lines.Count-1]=="" ? lines.Count-1 : lines.Count;
  return map;
 }
 static string Extract(Rule r,Line l){
  if(l==null)throw new FormatException("Duplicate "+r.Id);
  if(ListType(r))return String.Join(",",l.value.Split(',').Where(x=>Owned(r,x)));
  return l.value;
 }
 public string Capture(string text){
  var lines=Regex.Split(text,"\r?\n").ToList();
  var map=Parse(lines,new Dictionary<string,int>(StringComparer.OrdinalIgnoreCase));
  return String.Join("\t",rules.Select(r=>{
   Line l;string v=map.TryGetValue(r.Id,out l)?Extract(r,l):"~";
   Validate(r,v);return v;
  }));
 }
 public string Merge(string text,string data){
  var values=data.Split('\t');
  if(values.Length!=rules.Count)throw new FormatException("HUD schema");
  var nl=text.Contains("\r\n")?"\r\n":"\n";
  var lines=Regex.Split(text,"\r?\n").ToList();
  var ends=new Dictionary<string,int>(StringComparer.OrdinalIgnoreCase);
  var map=Parse(lines,ends);
  var add=new Dictionary<string,List<string>>(StringComparer.OrdinalIgnoreCase);
  for(int i=0;i<rules.Count;i++){
   var r=rules[i];var v=values[i];Validate(r,v);
   Line l;bool found=map.TryGetValue(r.Id,out l);
   if(found&&Extract(r,l)==v)continue;
   if(v=="~"){
    if(found&&(r.key=="BLOCKED"||r.key=="SCALE"||r.kind=="rect"))lines[l.index]=null;
    continue;
   }
   if(ListType(r)&&found)v=String.Join(",",l.value.Split(',').Where(x=>x!=""&&!Owned(r,x)).Concat(v.Split(',').Where(x=>x!="")));
   if(found){
    lines[l.index]=l.prefix+v.Replace("\n",nl);
    for(int j=1;j<l.count;j++)lines[l.index+j]=null;
   }else{
    if(!add.ContainsKey(r.section))add[r.section]=new List<string>();
    add[r.section].Add(r.key+"="+v.Replace("\n",nl));
   }
  }
  foreach(var pair in add.Where(p=>!ends.ContainsKey(p.Key))){lines.Add("["+pair.Key+"]");lines.AddRange(pair.Value);}
  foreach(var pair in add.Where(p=>ends.ContainsKey(p.Key)).OrderByDescending(p=>ends[p.Key]))lines.InsertRange(ends[pair.Key],pair.Value);
  return String.Join(nl,lines.Where(x=>x!=null));
 }
 public static string Pack(string json){
  using(var buf=new MemoryStream()){
   using(var zip=new GZipStream(buf,CompressionMode.Compress,true)){var bytes=Encoding.UTF8.GetBytes(json);zip.Write(bytes,0,bytes.Length);}
   return Convert.ToBase64String(buf.ToArray());
  }
 }
 public static string Unpack(string data){
  using(var zip=new GZipStream(new MemoryStream(Convert.FromBase64String(data)),CompressionMode.Decompress))
  using(var buf=new MemoryStream()){
   var chunk=new byte[4096];int n;
   while((n=zip.Read(chunk,0,chunk.Length))>0){if(buf.Length+n>262144)throw new FormatException("HUD too large");buf.Write(chunk,0,n);}
   return new UTF8Encoding(false,true).GetString(buf.ToArray());
  }
 }
}
