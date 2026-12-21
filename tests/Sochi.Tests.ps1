#Requires -Version 5.1
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
. "$root\TrackSochi.ps1"
$manifest=@(Get-SochiManifest)
if($manifest.Count -ne 11){throw 'catalog'}
function Assert-SochiIdle {}
$testRoot=Join-Path ([IO.Path]::GetTempPath()) ('sr-track-'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($testRoot)
try{
 $candidate=Join-Path $testRoot 'Second Library\steamapps\common\assettocorsa'
 [void][IO.Directory]::CreateDirectory("$candidate\content\tracks")
 [IO.File]::WriteAllText("$candidate\acs.exe",'fixture')
 if((Resolve-TrackLibrary @($candidate,$candidate,"$testRoot\missing")) -ne "$candidate\content\tracks"){throw 'Steam library selection'}
 $data=[Text.Encoding]::UTF8.GetBytes('track fixture')
 $hash=[BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($data)).Replace('-','')
 $fixture=@([pscustomobject]@{name='ui\ui_track.json';size=$data.Length;sha256=$hash})
 $bad=[byte[]]$data.Clone();$bad[0]=0
 $failed=$false
 try{Install-SochiStream $testRoot $fixture ([IO.MemoryStream]::new($bad))}catch{$failed=$true}
 if(!$failed -or @(Get-ChildItem -LiteralPath $testRoot -Force -Filter '.sr-sochi-*').Count){throw 'Bad transfer'}
 Install-SochiStream $testRoot $fixture ([IO.MemoryStream]::new($data))
 if(!(Test-SochiInstall $testRoot $fixture)){throw 'Missing track'}
 $failed=$false
 try{Install-SochiStream $testRoot $fixture ([IO.MemoryStream]::new($data))}catch{$failed=$true}
 if(!$failed){throw 'Existing install overwritten'}
 . "$root\Control.ps1" -Check
 Select-Section TrackTab
 if((View TrackTools).Visibility -ne 'Visible' -or (View Transfer).Visibility -ne 'Collapsed'){throw 'Track section'}
 'PASS track integrity, no overwrite and navigation'
}finally{
 if((Split-Path $testRoot -Leaf) -match '^sr-track-[a-f0-9]{32}$'){Remove-Item -LiteralPath $testRoot -Recurse -Force}
}
