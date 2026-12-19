function Get-HudPaths {
 $cfg=Join-Path $docs 'Assetto Corsa\cfg'
 $root="${env:ProgramFiles(x86)}\Steam\steamapps\common\assettocorsa"
 $paths=[ordered]@{layout="$cfg\acos.ini";img="$cfg\extension\state\imgui_settings.ini";stock="$cfg\gameplay.ini";python="$cfg\python.ini"}
 foreach($n in 'CMRT-Essential-HUD','APEX-HUD','comfy_map','Radar','RewindHUD'){$paths[$n]="$cfg\extension\state\lua\app\$n.ini"}
 foreach($n in 'D Tachometer','D Turbo','D Extra','WMPS3 HUD','WMMT HUD'){$paths[$n]="$root\apps\python\$n\config.ini"}
 $paths
}
function Read-HudDoc($path){
 Assert-AcPlainPath $path
 if((Get-Item -LiteralPath $path).Length -gt 1MB){throw 'Слишком большой файл HUD'}
 $doc=Read-AcText $path
 if((Get-AcHash (ConvertTo-AcBytes $doc $doc.Text)) -cne $doc.Hash){throw "Кодировка: $path"}
 $doc
}
function Get-HudCodec($id){
 if(!('ClubHud' -as [type])){Add-Type -Path "$PSScriptRoot\ClubHud.cs"}
 [ClubHud]::new("$PSScriptRoot\HudFields.txt",$id)
}
function Get-HudDisplay {
 $video=(Read-HudDoc (Join-Path $docs 'Assetto Corsa\cfg\video.ini')).Text
 $width=[regex]::Match($video,'(?m)^WIDTH=(\d+)').Groups[1].Value
 $height=[regex]::Match($video,'(?m)^HEIGHT=(\d+)').Groups[1].Value
 if(!$width -or !$height){throw 'Не удалось прочитать разрешение AC'}
 "${width}x$height"
}
function Export-ClubHud {
 Assert-Quiet @('HUD') $false
 $paths=Get-HudPaths
 $bundle=[ordered]@{version=1;display=(Get-HudDisplay);items=[ordered]@{}}
 foreach($id in $paths.Keys){
  if(![IO.File]::Exists($paths[$id])){
   if($id -in 'layout','img','stock','python'){throw "Не найден $id"}
   continue
  }
  $doc=Read-HudDoc $paths[$id]
  $codec=Get-HudCodec $id
  $values=$codec.Capture($doc.Text)
  if($id -eq 'layout' -and $values[0] -notmatch '[0-3]'){throw 'Не определён рабочий стол'}
  $bundle.items[$id]=$values
 }
 [ClubHud]::Pack(($bundle|ConvertTo-Json -Compress -Depth 4))
}
function Plan-ClubHud([string]$payload){
 Assert-Quiet @('HUD') $false
 $paths=Get-HudPaths
 $null=Get-HudCodec layout
 $bundle=[ClubHud]::Unpack($payload)|ConvertFrom-Json
 if($bundle.version -ne 1 -or $bundle.display -ne (Get-HudDisplay)){throw 'Другая версия HUD или разрешение экрана'}
 foreach($key in 'layout','img','stock','python'){if(!$bundle.items.PSObject.Properties[$key]){throw "Нет $key"}}
 foreach($prop in $bundle.items.PSObject.Properties){
  $id=$prop.Name
  if(!$paths.Contains($id) -or $prop.Value -isnot [string]){throw 'Неизвестный модуль HUD'}
  $path=$paths[$id]
  if(![IO.File]::Exists($path)){throw "Нет $id. Проверьте установку мода и первый запуск AC."}
  $doc=Read-HudDoc $path
  $codec=Get-HudCodec $id
  $new=$codec.Merge($doc.Text,$prop.Value)
  if($new -ceq $doc.Text){continue}
  if($codec.Merge($new,$prop.Value) -cne $new){throw "Ошибка проверки HUD: $id"}
  $bytes=ConvertTo-AcBytes $doc $new
  New-Change HUD $id $doc $bytes "HUD • $id"
 }
}
function Plan-CarFFB {
 Assert-Quiet @('CARFFB') $false
 $path=Join-Path $docs 'Assetto Corsa\cfg\user_ff.ini'
 if(![IO.File]::Exists($path)){return}
 $doc=Read-HudDoc $path
 $rx=[regex]'(?im)^(VALUE[ \t]*=[ \t]*)([0-9]+(?:\.[0-9]+)?)(?=[ \t]*\r?$)'
 $matchesFF=$rx.Matches($doc.Text)
 if($matchesFF.Count -ne [regex]::Matches($doc.Text,'(?im)^\s*VALUE\s*=').Count -or $matchesFF.Count -ne [regex]::Matches($doc.Text,'(?m)^\[[^\r\n]+\]').Count){throw 'Нестандартный user_ff.ini'}
 $changed=@($matchesFF|Where-Object {[double]$_.Groups[2].Value -ne 1}).Count
 if(!$changed){return}
 $new=$rx.Replace($doc.Text,{param($m)if([double]$m.Groups[2].Value -eq 1){return $m.Value};$m.Groups[1].Value+'1.000'})
 New-Change CARFFB 'cars' $doc (ConvertTo-AcBytes $doc $new) "FFB → 100% • машин: $changed из $($matchesFF.Count)"
}
