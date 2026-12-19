#Requires -Version 5.1
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
. "$root\ServiceEngine.ps1"
function Assert-Hud($pass,$reason){if(!$pass){throw $reason}}
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('sr-hud-'+[guid]::NewGuid().ToString('N'))
$docs=Join-Path $fixture 'Documents'
$vault=Join-Path $fixture 'Backups'
$dir=Join-Path $docs 'Assetto Corsa\cfg'
[void][IO.Directory]::CreateDirectory($dir)
function Assert-Quiet($selection,$writing){}
function Get-HudPaths {
 $dir=$script:dir
 [ordered]@{layout="$dir\acos.ini";img="$dir\imgui_settings.ini";stock="$dir\gameplay.ini";python="$dir\python.ini"}
}
try{
 $paths=Get-HudPaths
 $layout="[HEADER]`r`nVERSION=2`r`nDESKTOP_SELECTED=2`r`n[DESK_2_FORM_IMGUI_LUA_CMRT Essential HUD_WINDOW_7]`r`nVISIBLE=1`r`nPOSX=325`r`nPOSY=-42`r`nBLOCKED=1`r`n"
 $img="[AC_CHAT]`nremember_admin_passwords=0`n[IMGUI_APP_POS_SIZE_2]`nIMGUI_LUA_CMRT Essential HUD_WINDOW_7=325,-42,303,325,2`n[LUA_APPS]`nACTIVE=ext_controls,CMRT-Essential-HUD`n"
 [IO.File]::WriteAllText($paths.layout,$layout)
 [IO.File]::WriteAllText($paths.img,$img)
 [IO.File]::WriteAllText($paths.stock,"[GUI]`nSHOW_SECTORS=1`n[PHYSICS]`nRADIUS=123`n")
 [IO.File]::WriteAllText($paths.python,"[WATER_CUP]`nACTIVE=1`n[MOZA]`nACTIVE=1`n")
 [IO.File]::WriteAllText("$dir\video.ini","WIDTH=3840`nHEIGHT=1080`n")
 [IO.File]::WriteAllText("$dir\user_ff.ini","[one]`nVALUE=0.5`n[two]`nVALUE=1.200`n[three]`nVALUE=1.000`n")
 [IO.File]::WriteAllText("$dir\controls.ini","[STEER]`nFF_GAIN=0.7`nBUTTON=4")
 [IO.File]::WriteAllText("$dir\audio.ini","VOLUME=0.7")
 $payload=Export-ClubHud
 Assert-Hud (@(Plan-ClubHud $payload).Count -eq 0) 'Self comparison'
 [IO.File]::WriteAllText($paths.layout,$layout.Replace('325','50').Replace('-42','90').Replace('BLOCKED=1','SCALE=0.500'))
 [IO.File]::WriteAllText($paths.img,$img.Replace('325,-42','30,10').Replace('ext_controls,CMRT-Essential-HUD','PureConfig').Replace('passwords=0','passwords=1'))
 [IO.File]::WriteAllText($paths.stock,"[GUI]`nSHOW_SECTORS=0`n[PHYSICS]`nRADIUS=6`n")
 [IO.File]::WriteAllText($paths.python,"[WATER_CUP]`nACTIVE=0`n[MOZA]`nACTIVE=0`n")
 $before=@{}
 foreach($file in Get-ChildItem $dir -File){$before[$file.Name]=(Get-FileHash $file.FullName).Hash}
 $plan=@(Plan-ClubHud $payload)
 Assert-Hud ($plan.Count -eq 4) 'Wrong file count'
 Commit-Changes $plan
 Assert-Hud (@(Plan-ClubHud $payload).Count -eq 0) 'HUD diff after write'
 Assert-Hud ((Get-Content $paths.img -Raw).Contains('ACTIVE=PureConfig,CMRT-Essential-HUD')) 'Other Lua settings'
 Assert-Hud ((Get-Content $paths.img -Raw).Contains('passwords=1')) 'Chat'
 Assert-Hud ((Get-Content $paths.stock -Raw).Contains('RADIUS=6')) 'Physics'
 Assert-Hud ((Get-Content $paths.python -Raw).Contains("[MOZA]`nACTIVE=0")) 'MOZA'
 Assert-Hud ((Get-Content $paths.layout -Raw).Contains("POSY=-42`r`nBLOCKED=1")) 'Position'
 foreach($name in 'user_ff.ini','controls.ini','video.ini','audio.ini'){Assert-Hud ((Get-FileHash "$dir\$name").Hash -eq $before[$name]) $name}
 $back=(Get-ChildItem $vault -Directory -Filter '*_HUD_*')[0].FullName
 Commit-Changes @(Plan-Restore $back)
 $ff=@(Plan-CarFFB)
 Assert-Hud ($ff.Count -eq 1 -and $ff[0].Label.Contains('2 из 3')) 'Incorrect FFB preview'
 Commit-Changes $ff
 Assert-Hud (@(Plan-CarFFB).Count -eq 0) 'FFB reset'
 $back=(Get-ChildItem $vault -Directory -Filter '*_CARFFB_*')[0].FullName
 Commit-Changes @(Plan-Restore $back)
 foreach($name in $before.Keys){Assert-Hud ((Get-FileHash "$dir\$name").Hash -eq $before[$name]) "Restore $name"}
 'PASS HUD, independent car FFB, protected controls/audio/video, byte-exact rollback'
}finally{
 if((Split-Path $fixture -Leaf) -match '^sr-hud-[a-f0-9]{32}$' -and [IO.Path]::GetFullPath($fixture).StartsWith([IO.Path]::GetTempPath())){Remove-Item -LiteralPath $fixture -Recurse -Force}
}
