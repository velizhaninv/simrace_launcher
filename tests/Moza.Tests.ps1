#Requires -Version 5.1
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
. "$root\Moza.ps1"
function Expect($ok,$msg){if(!$ok){throw $msg}}
function Fixture($name,$id,$kind='Motor',$official=$false){
 $m=[IO.MemoryStream]::new()
 $zip=[IO.Compression.ZipArchive]::new($m,[IO.Compression.ZipArchiveMode]::Create,$true)
 foreach($key in 'metadata','preset'){
  $w=[IO.StreamWriter]::new($zip.CreateEntry("$key.json").Open())
  $w.Write((@{deviceType=$kind;devices=@('R9');name=$name;id=$id;isOfficial=$official;deviceParams=@{gain=1}}|ConvertTo-Json))
  $w.Dispose()
 }
 $zip.Dispose()
 try{Read-MozaPreset $m.ToArray()}finally{$m.Dispose()}
}
$dir=Join-Path ([IO.Path]::GetTempPath()) ('sr-moza-'+[guid]::NewGuid().ToString('N'))
$lib=Join-Path $dir 'Presets'
try{
 [void][IO.Directory]::CreateDirectory("$lib\Motor")
 [void][IO.Directory]::CreateDirectory("$lib\Pedals")
 [IO.File]::WriteAllText("$lib\config.ini",'untouched')
 $id=[guid]::NewGuid().ToString()
 $a=Fixture 'Drift' $id
 $pedalFixture=Fixture 'Педали' ([guid]::NewGuid().ToString()) 'Pedals'
 $packet=Get-MozaPacket @($a,$pedalFixture)
 $plan=@(Get-MozaPlan $lib $packet)
 Expect ($plan.Count -eq 2) 'preview'
 Write-MozaPlan $lib $plan
 Expect (@(Get-MozaPlan $lib $packet).Count -eq 0) 'idempotence'
 $changed=Fixture 'Track' $id
 $update=@(Get-MozaPlan $lib (Get-MozaPacket @($changed)))
 Write-MozaPlan $lib $update
 $saved=Get-ChildItem "$dir\SIMRACE-Backups" -Recurse -File
 Expect ([Convert]::ToBase64String([IO.File]::ReadAllBytes($saved.FullName)) -ceq $a.Data) 'backup'
 Expect ([IO.File]::ReadAllText("$lib\config.ini") -eq 'untouched') 'active config changed'
 foreach($test in @({Fixture 'IRACING' $id},{Fixture 'Stock' $id 'Motor' $true},{Fixture 'X' '../oops'},{Fixture 'X' $id 'Steering Wheel'},{Get-MozaPlan $lib (Get-MozaPacket @((Fixture 'Track' ([guid]::NewGuid().ToString()))))})){
  $failed=$false;try{& $test}catch{$failed=$true}
  Expect $failed 'invalid profile accepted'
 }
 . "$root\Control.ps1" -Check
 (View MozaList).ItemsSource=@($a,$pedalFixture)
 Select-Section MozaTab
 Expect ((View MozaTools).Visibility -eq 'Visible' -and (View Capture).Visibility -eq 'Collapsed') 'navigation'
 (View MozaList).SelectAll()
 Expect ((Get-MozaPacket (View MozaList).SelectedItems) -ceq $packet) 'selection'
 'PASS MOZA preview, install, update, conflict checks, backup and UI'
}finally{
 if((Split-Path $dir -Leaf) -match '^sr-moza-[a-f0-9]{32}$'){Remove-Item -LiteralPath $dir -Force -Recurse}
}
