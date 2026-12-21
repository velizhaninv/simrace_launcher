# Fixed AC graphics profile. Never accept paths from the network.
function Get-GraphicsPaths {
 $cfg=Join-Path $docs 'Assetto Corsa\cfg'
 $paths=[ordered]@{video="$cfg\video.ini"}
 foreach($id in 'extra_fx','graphics_adjustments','lighting_fx','particles_fx','rain_fx','weather_fx'){
  $paths[$id]="$cfg\extension\$id.ini"
 }
 $paths
}
function Get-GraphicsDependencies($root){
 if(!$root){throw 'Не найдена Assetto Corsa'}
 $hashes=[ordered]@{}
 foreach($file in 'extension\config\data_manifest.ini','dwrite.dll','system\cfg\ppfilters\Natural_Mod.ini','extension\lua\pp-filters\HighBlur - ACRealism\filter.lua','extension\lua\pp-filters\HighBlur - ACRealism\shader.fx','extension\lua\weather\sol\weather.lua','extension\lua\weather-controllers\pureCtrl static\controller.lua','dxgi.dll','ReShadePreset.ini','reshade-shaders\Shaders\DLSS5_Feed.fx','reshade-shaders\Shaders\lumenite_Kernel.fx'){
  $p=Join-Path $root $file
  if(![IO.File]::Exists($p)){throw "Нет компонента: $file"}
  Assert-AcPlainPath $p
  $hashes[$file]=(Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
 }
 if(!([IO.File]::ReadAllText("$root\ReShade.ini") -match '(?im)^PresetPath=\.\\ReShadePreset\.ini\s*$')){throw 'Проверьте активный пресет ReShade'}
 $hashes
}
function Get-GraphicsPacket($root){
 $paths=Get-GraphicsPaths
 $data=[ordered]@{deps=Get-GraphicsDependencies $root}
 foreach($id in $paths.Keys){$data[$id]=(Read-HudDoc $paths[$id]).Text}
 if($data.video -notmatch '(?m)^FILTER=Natural_Mod\s*$' -or $data.graphics_adjustments -notmatch '(?m)^IMPLEMENTATION=HighBlur - ACRealism\s*$' -or $data.weather_fx -notmatch "(?m)^CONTROLLER='pureCtrl static'\s*$" -or $data.weather_fx -notmatch '(?m)^IMPLEMENTATION=sol\s*$'){throw 'Изменился набор модов №14. Требуется проверка зависимостей'}
 $packet=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($data|ConvertTo-Json -Compress)))
 if($packet.Length -gt 7200){throw 'Графический профиль слишком большой'}
 $packet
}
function Merge-GraphicsVideo($source,$local){
 $keys=@{}
 foreach($side in 'source','local'){
  $section='';$seen=@{}
  $lines=if($side -eq 'source'){$source}else{$local}
  $parts=[regex]::Split($lines,'(\r?\n)')
  for($i=0;$i -lt $parts.Length;$i+=2){
   $line=$parts[$i]
   if($line -match '^\[([A-Z_]+)\]'){$section=$Matches[1];continue}
   if($line -notmatch '^([A-Z0-9_]+)=(.*)$'){continue}
   $key=$Matches[1];$value=$Matches[2];$name="$section.$key"
   if($section -notin 'CUBEMAP','EFFECTS','MIRROR','POST_PROCESS','SATURATION' -and $name -notin 'ASSETTOCORSA.WORLD_DETAIL','VIDEO.AAQUALITY','VIDEO.AASAMPLES','VIDEO.ANISOTROPIC','VIDEO.DISABLE_LEGACY_HDR','VIDEO.SHADOW_MAP_SIZE'){continue}
   if($seen[$name]){throw "Дубликат $name"}
   $seen[$name]=1
   if($side -eq 'source'){$keys[$name]=$value}
   elseif($keys.ContainsKey($name)){$parts[$i]="$key=$($keys[$name])"}
  }
 }
 if(!$keys['POST_PROCESS.FILTER']){throw 'Нет фильтра в эталоне'}
 foreach($name in $keys.Keys){if(!$seen[$name]){throw "Не найден параметр $name"}}
 $parts -join ''
}
function Plan-Graphics($packet,$root){
 $data=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($packet))|ConvertFrom-Json
 $deps=Get-GraphicsDependencies $root
 $diff=@($deps.Keys|Where-Object {$deps[$_] -cne $data.deps.$_})
 if($diff.Count){throw "Различаются компоненты: $($diff -join ', ')"}
 $paths=Get-GraphicsPaths
 foreach($id in $paths.Keys){
  $doc=Read-HudDoc $paths[$id]
  $new=$data.$id
  if($new -isnot [string] -or !$new.Trim()){throw "Нет данных $id"}
  if($id -eq 'video'){$new=Merge-GraphicsVideo $new $doc.Text}
  if($new -cne $doc.Text){New-Change Graphics $id $doc (ConvertTo-AcBytes $doc $new) "$id.ini"}
 }
}
