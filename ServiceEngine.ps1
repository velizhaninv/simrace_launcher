$ErrorActionPreference='Stop'
. "$PSScriptRoot/AcServer.Core.ps1"
if(!('Fields' -as [type])){Add-Type -Path "$PSScriptRoot/Fields.cs"}
$docs=[Environment]::GetFolderPath('MyDocuments')
$pack=Join-Path $PSScriptRoot 'Эталон.sim'
$vault=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'SIMRACE/Service/Backups'
$games=[ordered]@{AC='Assetto Corsa';ACC='Assetto Corsa Competizione';ETS='Euro Truck Simulator 2'}
$files=@{
 AC=[ordered]@{acff='controls.ini';acv='video.ini';aca='audio.ini';ach='gameplay.ini'}
 ACC=[ordered]@{ccff='controls.json';ccm='menuSettings.json';cch='hud.json'}
 ETS=[ordered]@{etv='config.cfg';eta='config_local.cfg';eth='config.cfg';etff='controls.sii'}
}
$script:etsPath=''
function Get-EtsProfiles {
 $root=Join-Path $docs 'Euro Truck Simulator 2'
 foreach($folder in 'profiles','steam_profiles'){
  $dir=Join-Path $root $folder
  if(![IO.Directory]::Exists($dir)){continue}
  foreach($p in Get-ChildItem -LiteralPath $dir -Directory){
   if(![IO.File]::Exists("$($p.FullName)/controls.sii")){continue}
   Assert-AcPlainPath $p.FullName
   $name=$p.Name
   if($name -match '^(?:[0-9A-F]{2})+$'){
    try{
     $bytes=for($j=0;$j -lt $name.Length;$j+=2){[Convert]::ToByte($name.Substring($j,2),16)}
     $name=[Text.UTF8Encoding]::new($false,$true).GetString([byte[]]$bytes)
    }catch{$name=$p.Name}
   }
   $hud=if([IO.File]::Exists("$($p.FullName)/config.cfg")){'с HUD'}else{'без HUD'}
   [pscustomobject]@{FullName=$p.FullName;Title="$name  /  $folder  /  $hud"}
  }
 }
}
function Resolve-Game($game,$profilePath=$script:etsPath){
 $root=switch($game){
  AC {Join-Path $docs 'Assetto Corsa/cfg'}
  ACC {Join-Path $docs 'Assetto Corsa Competizione/Config'}
  ETS {Join-Path $docs 'Euro Truck Simulator 2'}
  default {throw 'Неизвестная игра'}
 }
 if($game -eq 'ETS'){
  $profiles=@(Get-EtsProfiles | Where-Object {$_.FullName -eq $profilePath})
  if($profiles.Count -ne 1){throw 'Выберите профиль ETS2 на главной странице.'}
 }
 foreach($id in $files[$game].Keys){
  $dir=$root
  if($game -eq 'ETS' -and $id -ne 'etv'){$dir=$profiles[0].FullName}
  $path=Join-Path $dir $files[$game][$id]
  if($id -eq 'eth' -and ![IO.File]::Exists($path)){continue}
  if(![IO.File]::Exists($path)){throw "Не найден $path"}
  Assert-AcPlainPath $path
  if((Get-Item -LiteralPath $path).Length -gt 8MB){throw "Слишком большой файл $path"}
  $doc=Read-AcText $path
  if((Get-AcHash (ConvertTo-AcBytes $doc $doc.Text)) -ne $doc.Hash){throw "Кодировка $path"}
  try{$fields=[Fields]::new($id,$doc.Text)}catch{throw "$path • $_"}
  [pscustomobject]@{Id=$id;Doc=$doc;Fields=$fields}
 }
}
function Assert-Quiet($selection,[bool]$writing){
 $names=@{AC='acs,acs_x86,AssettoCorsa,Content Manager,ContentManager,CM';ACC='AC2-Win64-Shipping,acc';ETS='eurotrucks2';Server='acServer,acServer1,acServerWrapper,AssettoServer,Content Manager,Content Manager Safe,ContentManager,CM'}
 foreach($g in $selection){
  if($g -in 'HUD','CARFFB','Graphics'){$g='AC'}
  $running=@(Get-Process -Name ($names[$g].Split(',')) -ErrorAction SilentlyContinue)
  if($running.Count){throw "Закройте $($running[0].ProcessName) и повторите."}
 }
 if($writing -and (Test-Path "$env:windir/System32/uwfmgr.exe")){
  $uwf=Get-CimInstance -Namespace 'root\standardcimv2\embedded' -ClassName UWF_Filter -OperationTimeoutSec 5
  if(!$uwf -or $null -eq $uwf.CurrentEnabled -or $uwf.CurrentEnabled){throw 'Проверьте UWF. Отключите защиту и перезагрузите ПК.'}
 }
}
function Save-Record($path,$obj){
 $payload=ConvertTo-Json -InputObject $obj -Depth 12 -Compress
 $bytes=[Text.Encoding]::UTF8.GetBytes($payload)
 $tmp="$path.$([guid]::NewGuid()).tmp"
 try{
  [IO.File]::WriteAllText($tmp,((Get-AcHash $bytes)+"`n"+$payload))
  $null=Read-Record $tmp
  if([IO.File]::Exists($path)){
   Assert-AcPlainPath $path
   [IO.File]::Replace($tmp,$path,"$path.$(Get-Date -Format yyyyMMdd-HHmmssfff).bak")
  }else{[IO.File]::Move($tmp,$path)}
 }finally{if([IO.File]::Exists($tmp)){[IO.File]::Delete($tmp)}}
}
function Read-Record($path){
 if(![IO.File]::Exists($path)){throw "Нет файла $path"}
 Assert-AcPlainPath $path
 if((Get-Item -LiteralPath $path).Length -gt 4MB){throw 'Слишком большой пакет'}
 $parts=[IO.File]::ReadAllText($path).Split([char]10,2)
 if($parts.Count -ne 2 -or $parts[0] -cne (Get-AcHash ([Text.Encoding]::UTF8.GetBytes($parts[1])))){throw 'Контрольная сумма не совпадает. Запись отменена.'}
 $data=ConvertFrom-Json -InputObject $parts[1]
 if($data.Version -ne 1){throw 'Версия не поддерживается'}
 $data
}
function Export-Games($selection){
 Assert-Quiet $selection $false
 $all=@{}
 if([IO.File]::Exists($pack)){
  $old=Read-Record $pack
  foreach($g in $games.Keys){if($old.Data.PSObject.Properties[$g]){$all[$g]=$old.Data.$g}}
 }
 foreach($g in $selection){
  $values=@{}
  foreach($f in Resolve-Game $g){
   $null=$f.Fields.Apply($f.Fields.Values)
   $values[$f.Id]=$f.Fields.Values
  }
  $all[$g]=@{PC=$env:COMPUTERNAME;Date=(Get-Date -Format 'dd.MM.yy HH:mm');Values=$values}
 }
 Save-Record $pack @{Version=1;Data=$all}
}
function New-Change($g,$id,$doc,$bytes,$label){
 [pscustomobject]@{Game=$g;Id=$id;Doc=$doc;Bytes=$bytes;Label=$label;After=(Get-AcHash $bytes)}
}
function Plan-Games($selection){
 Assert-Quiet $selection $false
 $data=(Read-Record $pack).Data
 foreach($g in $selection){
  if(!$data.PSObject.Properties[$g]){throw "$g отсутствует в эталоне"}
  foreach($f in Resolve-Game $g){
   $id=$f.Id
   $entry=$data.$g.Values.PSObject.Properties[$id]
   if(!$entry -and $id -eq 'eth'){continue}
   if(!$entry -or $entry.Value -isnot [pscustomobject] -or !@($entry.Value.PSObject.Properties).Count){throw "Неполный эталон • $g / $id"}
   $updates=[Collections.Generic.Dictionary[string,string]]::new()
   foreach($p in $data.$g.Values.$id.PSObject.Properties){
    if($p.Value -isnot [string] -or !$f.Fields.Values.ContainsKey($p.Name)){throw "$g • несовместимый параметр $($p.Name)"}
    if($f.Fields.Values[$p.Name] -cne $p.Value){$updates.Add($p.Name,$p.Value)}
   }
   if($updates.Count){
    $null=$f.Fields.Apply($f.Fields.Values)
    $next=$f.Fields.Apply($updates)
    $bytes=ConvertTo-AcBytes $f.Doc $next
    New-Change $g $id $f.Doc $bytes "$g   $([IO.Path]::GetFileName($f.Doc.Path))   •   изменений $($updates.Count)"
   }
  }
 }
}
function Plan-ClubServers($dir,[bool]$append){
 $number=Get-AcComputerNumber
 if(!$number -or [int]$number -notin (1..14)){throw 'Не определён номер кокпита 1–14'}
 $presets=@(Get-AcPresets $dir)
 if(!$presets.Count){throw 'Пресеты серверов AC не найдены'}
 $names=@{}
 $selected=@(foreach($preset in $presets){
  if($preset.Error){throw "$($preset.Id) • $($preset.Error)"}
  $name=$preset.Name.TrimEnd()
  $target=$name
  if($name -match '\s+([0-9]+)$'){
   if($Matches[1] -match '^(?:0?[1-9]|1[0-4])$'){$target=Get-AcNumberedName $name $number}
  }elseif($append){$target=Get-AcNumberedName $name $number $true}
  if($names.ContainsKey($target) -and $names[$target] -ne $name){throw "Два пресета получат имя «$target». Проверьте их в Content Manager."}
  $names[$target]=$name
  if($target -cne $name){$preset}
 })
 if(!$selected.Count){return}
 foreach($row in New-AcRenamePlan $selected $number $append){
  New-Change Server $row.Preset.Id $row.Document $row.NewBytes "$($row.Before) → $($row.After)"
 }
}
function Plan-Servers($dir){
 $number=Get-AcComputerNumber
 if(!$number){throw "В имени $env:COMPUTERNAME нет номера после дефиса или подчёркивания"}
 Assert-Quiet Server $false
 $presets=@(Get-AcPresets $dir)
 if(!$presets.Count){throw 'Укажите папку с пресетами SERVER_00, SERVER_01 и т. д.'}
 foreach($row in New-AcRenamePlan $presets $number){
  New-Change Server $row.Preset.Id $row.Document $row.NewBytes "$($row.Before)   →   $($row.After)"
 }
}
function Write-Change($c,$dir){
 $path=$c.Doc.Path
 $swap=$path+'.'+[guid]::NewGuid().ToString('N')+'.old'
 Write-AcAtomic $path $c.Bytes $c.Doc.Hash $swap
 if((Get-AcHash ([IO.File]::ReadAllBytes($swap))) -cne $c.Doc.Hash){throw "Конфликт. Сохранена версия $swap"}
 [IO.File]::Delete($swap)
 if((Get-AcHash ([IO.File]::ReadAllBytes($path))) -cne $c.After){throw "Ошибка проверки $path"}
}
function Commit-Changes([object[]]$plan){
 if(!$plan.Count){return}
 $selection=@($plan.Game|Sort-Object -Unique)
 Assert-Quiet $selection $true
 $dir=Join-Path $vault ("$(Get-Date -Format yyyyMMdd-HHmmssfff)_"+($selection -join '-')+'_'+[guid]::NewGuid().ToString('N').Substring(0,6))
 [void][IO.Directory]::CreateDirectory($dir)
 Assert-AcPlainPath $dir
 $rows=@()
 foreach($c in $plan){
  $path=$c.Doc.Path
  if($c.Game -eq 'Server' -and (Get-AcHash (ConvertTo-AcBytes $c.Doc $c.Doc.Text)) -cne $c.Doc.Hash){throw "Кодировка $path"}
  Assert-AcPlainPath $path
  if((Get-Item -LiteralPath $path).IsReadOnly -or (Get-AcHash ([IO.File]::ReadAllBytes($path))) -cne $c.Doc.Hash){throw "Файл изменился или защищён • $path"}
  $i=$rows.Count
  [IO.File]::WriteAllBytes("$dir/$i.before",$c.Doc.Bytes)
  [IO.File]::WriteAllBytes("$dir/$i.after",$c.Bytes)
  $rows+=@{Game=$c.Game;Id=$c.Id;Path=$path;Before=$c.Doc.Hash;After=$c.After}
  $null=Read-Snapshot $dir $i $rows[$i]
 }
 Save-Record "$dir/index.sim" @{Version=1;PC=$env:COMPUTERNAME;Rows=$rows}
 $done=@()
 try{
  foreach($c in $plan){
   Assert-Quiet @($c.Game) $true
   $done+=@($c)
   Write-Change $c $dir
  }
 }catch{
  $reason=$_.Exception.Message
  $bad=@()
  foreach($c in $done){
   try{
    $now=Read-AcText $c.Doc.Path
    if($now.Hash -ceq $c.Doc.Hash){continue}
    if($now.Hash -cne $c.After){throw 'Конфликт'}
    Write-Change (New-Change $c.Game $c.Id $now $c.Doc.Bytes '') $dir
   }catch{$bad+=$c.Doc.Path}
  }
  if($bad.Count){throw "$reason • Не удалось откатить $bad • $dir"}
  throw "$reason • Записанные изменения отменены."
 }
}
function Read-Snapshot($dir,$i,$row){
 $a=Read-AcText "$dir/$i.before"
 $b=Read-AcText "$dir/$i.after"
 if($a.Hash -cne $row.Before -or $b.Hash -cne $row.After){throw 'Копия повреждена'}
 @($a,$b)
}
function Plan-Restore($dir){
 $index=Read-Record "$dir/index.sim"
 if($index.PC -ne $env:COMPUTERNAME){throw 'Копия другого ПК'}
 $i=0
 foreach($r in $index.Rows){
  $a,$b=Read-Snapshot $dir $i $r
  $i++
  Assert-AcPlainPath $r.Path
  $doc=Read-AcText $r.Path
  if($doc.Hash -ceq $a.Hash){continue}
  if($r.Game -eq 'Graphics'){
   if((Get-GraphicsPaths)[$r.Id] -ne $r.Path -or $doc.Hash -cne $b.Hash){throw 'Настройки графики изменились'}
   $bytes=$a.Bytes
  }elseif($r.Game -in 'HUD','CARFFB'){
   $expected=if($r.Game -eq 'HUD'){(Get-HudPaths)[$r.Id]}else{Join-Path $docs 'Assetto Corsa\cfg\user_ff.ini'}
   if(!$expected -or $r.Path -ne $expected -or $doc.Hash -cne $b.Hash){throw "После записи файл изменён: $($r.Path)"}
   $bytes=$a.Bytes
  }elseif($r.Game -eq 'Server'){
   if([IO.Path]::GetFileName($r.Path) -ne 'server_cfg.ini' -or $doc.Hash -cne $b.Hash){throw "Сервер изменился • $($r.Path)"}
   $bytes=$a.Bytes
  }else{
   $target=$script:etsPath
   if($r.Game -eq 'ETS' -and $r.Id -ne 'etv'){$target=[IO.Path]::GetDirectoryName($r.Path)}
   if($r.Id -eq 'etv'){
    if($r.Path -ne (Join-Path $docs 'Euro Truck Simulator 2\config.cfg')){throw 'Изменился путь игры'}
    $local=@($doc)
   }else{$local=@(Resolve-Game $r.Game $target | Where-Object {$_.Id -eq $r.Id -and $_.Doc.Path -eq $r.Path})}
   if($local.Count -ne 1){throw 'Изменился путь игры'}
   $before=[Fields]::new($r.Id,$a.Text)
   $after=[Fields]::new($r.Id,$b.Text)
   $current=[Fields]::new($r.Id,$doc.Text)
   $undo=[Collections.Generic.Dictionary[string,string]]::new()
   foreach($key in $before.Values.Keys){
    if($before.Values[$key] -cne $after.Values[$key]){
     if(!$current.Values.ContainsKey($key)){throw "Нет параметра $key"}
     $undo.Add($key,$before.Values[$key])
    }
   }
   $bytes=ConvertTo-AcBytes $doc ($current.Apply($undo))
  }
  if((Get-AcHash $bytes) -cne $doc.Hash){New-Change $r.Game $r.Id $doc $bytes "Вернуть • $($r.Path)"}
 }
}
. "$PSScriptRoot\HudService.ps1"
. "$PSScriptRoot\Graphics.ps1"
