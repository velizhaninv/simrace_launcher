#Requires -Version 5.1
# Loads real WPF XAML without showing windows or starting launcher/Steam/services.
$ErrorActionPreference='Stop'
if($env:OS -ne 'Windows_NT'){'SKIP: WPF semantic smoke test requires Windows';return}
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase
$root=Split-Path $PSScriptRoot -Parent;$count=0
foreach($file in 'SimraceLauncher.ps1','Fleet.ps1','Stats.ps1','UwfPanel.ps1','LauncherSettings.ps1'){
 $source=Get-Content (Join-Path $root $file) -Raw -Encoding UTF8
 foreach($m in [regex]::Matches($source,'(?ms)\[xml\]\$(\w+)\s*=\s*@''\r?\n(.*?)\r?\n''@')){
  $xaml=[xml]$m.Groups[2].Value
  $window=[Windows.Markup.XamlReader]::Load([Xml.XmlNodeReader]::new($xaml))
  try{
   foreach($b in [regex]::Matches($m.Groups[2].Value,'<Button\b[^>]*\bx:Name="([^"]+)"')){
    if(-not $window.FindName($b.Groups[1].Value)){throw "Missing WPF control $($b.Groups[1].Value) in $file"}
   }
   $count++
  }finally{if($window -is [Windows.Window]){$window.Close()}}
 }
}
if($count -lt 6){throw "Not all expected XAML windows loaded ($count)"}
"PASS: $count actual WPF windows loaded; named button controls resolve; no windows shown"
