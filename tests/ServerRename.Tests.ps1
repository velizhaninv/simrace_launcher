#Requires -Version 5.1
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
. "$root\Control.ps1" -Check
Select-Section ServerTab
if((View ServerTools).Visibility -ne 'Visible' -or (View Transfer).Visibility -ne 'Collapsed'){throw 'Navigation'}
. "$root\ServiceEngine.ps1"
function Get-AcComputerNumber {'7'}
function Assert-Quiet($selection,$writing){}
$tmp=Join-Path ([IO.Path]::GetTempPath()) ('sr-rename-'+[guid]::NewGuid().ToString('N'))
$vault=Join-Path $tmp 'backups'
$dir=Join-Path $tmp 'presets'
try{
 $i=0
 foreach($name in 'GERMAN 13','BMW Tournament','DRIFT 228','ALREADY 7'){
  $folder=Join-Path $dir ("SERVER_0"+$i++)
  [void][IO.Directory]::CreateDirectory($folder)
  [IO.File]::WriteAllText("$folder\server_cfg.ini","[SERVER]`r`nNAME=$name!suffix`r`nTRACK=mugello`r`n[__CM_SERVER]`r`nNAME=$name`r`n")
 }
 $file="$dir\SERVER_00\server_cfg.ini"
 $old=[IO.File]::ReadAllText($file)
 $a=@(Plan-ClubServers $dir $false)
 if($a.Count -ne 1 -or $a[0].Game -cne 'Server'){throw 'Default selection'}
 $a=@(Plan-ClubServers $dir $true)
 if($a.Count -ne 2){throw 'Append missing'}
 Commit-Changes $a
 if([IO.File]::ReadAllText($file) -cne $old.Replace('GERMAN 13','GERMAN 7')){throw 'Wrong edit'}
 if(@(Plan-ClubServers $dir $true).Count){throw 'Repeat edit'}
 $copy=Get-ChildItem $vault -Directory|Select-Object -First 1
 $restore=@(Plan-Restore $copy.FullName)
 Commit-Changes $restore
 if([IO.File]::ReadAllText($file) -cne $old){throw 'Restore'}
 [IO.File]::AppendAllText($file,';changed')
 $blocked=$false
 try{Commit-Changes $a}catch{$blocked=$true}
 if(!$blocked){throw 'Stale preview accepted'}
 'PASS server UI, preview, append, rename, restore, conflict'
}finally{
 if((Split-Path $tmp -Leaf) -match '^sr-rename-[a-f0-9]{32}$'){Remove-Item -LiteralPath $tmp -Recurse -Force}
}
