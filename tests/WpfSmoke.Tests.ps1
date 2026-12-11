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
   $admin=$window.FindName('AdminPanel')
   if($admin){
    $admin.Visibility='Visible'
    foreach($name in 'AdminMenu','AdminManagementPanels','AdminFleetTools'){$control=$window.FindName($name);if($control){$control.Visibility='Visible'}}
    foreach($name in 'AdminLogin','AdminConfirm'){$control=$window.FindName($name);if($control){$control.Visibility='Collapsed'}}
    foreach($width in 1920,1366){
     $height=$(if($width -eq 1920){1080}else{768})
     $window.Content.Measure([Windows.Size]::new($width,$height))
     $window.Content.Arrange([Windows.Rect]::new(0,0,$width,$height));$window.Content.UpdateLayout()
     foreach($name in 'BtnAdminFleet','BtnAdminSystem','BtnAdminClose'){
      $control=$window.FindName($name);if(-not $control){continue}
      $point=$control.TranslatePoint([Windows.Point]::new(0,0),$window.Content)
      if($point.X -lt 0 -or $point.Y -lt 0 -or $point.X+$control.ActualWidth -gt $width+1 -or $point.Y+$control.ActualHeight -gt $height+1){throw "Admin menu control $name clipped at ${width}x$height ($point)"}
     }
    }
   }
   $count++
  }finally{if($window -is [Windows.Window]){$window.Close()}}
 }
}
if($count -lt 6){throw "Not all expected XAML windows loaded ($count)"}
"PASS: $count actual WPF windows loaded; named button controls resolve; no windows shown"
