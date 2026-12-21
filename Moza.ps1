# MOZA library only. Never write config.ini, calibration, bindings or active device settings.
Add-Type -AssemblyName System.IO.Compression
function Assert-MozaPath($path){
 $item=Get-Item -LiteralPath $path -Force -ErrorAction Stop
 while($item){
  if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Ссылки в пути MOZA запрещены'}
  if($item -is [IO.FileInfo]){$item=$item.Directory}else{$item=$item.Parent}
 }
}
function Read-MozaPreset([byte[]]$bytes){
 if(!$bytes -or $bytes.Length -gt 5400){throw 'Недопустимый размер пресета'}
 $stream=[IO.MemoryStream]::new($bytes,$false)
 try{
  $zip=[IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Read)
  if($zip.Entries.Count -ne 2 -or !$zip.GetEntry('preset.json') -or !$zip.GetEntry('metadata.json')){throw 'Неизвестный формат MOZA'}
  foreach($entry in $zip.Entries){
   if($entry.Length -gt 65536){throw 'Слишком большой JSON'}
   $reader=[IO.StreamReader]::new($entry.Open())
   try{
    $buf=New-Object char[] 65537
    $n=$reader.ReadBlock($buf,0,$buf.Length)
    if($n -ge $buf.Length){throw 'Превышен размер JSON'}
    $obj=[string]::new($buf,0,$n)|ConvertFrom-Json -ErrorAction Stop
    if($entry.FullName -ceq 'preset.json'){$j=$obj}
   }finally{$reader.Dispose()}
  }
 }finally{if($zip){$zip.Dispose()};$stream.Dispose()}
 if($j.id -isnot [string] -or $j.id -cnotmatch '^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}\z' -or
    $j.isOfficial -isnot [bool] -or $j.isOfficial -or !$j.deviceParams -or
    $j.name -isnot [string] -or $j.name -notmatch '^[^\x00-\x1f]{1,100}\z' -or $j.name -match 'i\s*racing' -or
    $j.deviceType -isnot [string] -or $j.deviceType -cnotin 'Motor','Pedals' -or
    @($j.devices).Count -ne 1 -or [string]$j.devices -notmatch '^[a-z0-9 ._-]{1,32}\z'){throw 'Не поддерживается этот профиль MOZA'}
 $model=[string]$j.devices
 [pscustomobject]@{Id=$j.id;Kind=$j.deviceType;Model=$model;Title="$model · $($j.name)";Name=$j.name;Data=[Convert]::ToBase64String($bytes)}
}
function Get-MozaCatalog($root){
 Assert-MozaPath $root
 foreach($kind in 'Motor','Pedals'){
  $dir=Join-Path $root $kind
  if(![IO.Directory]::Exists($dir)){continue}
  Assert-MozaPath $dir
  foreach($file in Get-ChildItem -LiteralPath $dir -File -Filter '*.mzpreset'){
   if($file.Length -gt 5400 -or $file.BaseName -notmatch '^[a-f0-9-]{36}$' -or $file.Attributes -band [IO.FileAttributes]::ReparsePoint){continue}
   try{$preset=Read-MozaPreset ([IO.File]::ReadAllBytes($file.FullName))}catch{continue}
   if($preset.Id -ceq $file.BaseName -and $preset.Kind -ceq $kind){$preset}
  }
 }
}
function Get-MozaDestination {
 Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'MOZA Pit House\Presets'
}
function Get-MozaSource {
 $user=(Get-Content "$PSScriptRoot\apps.json" -Raw -Encoding UTF8|ConvertFrom-Json).guestUser
 if($user -notmatch '^[\w .-]+$' -or $user -in '.','..'){throw 'Проверьте имя игрока в лаунчере'}
 "$env:SystemDrive\Users\$user\Documents\MOZA Pit House\Presets"
}
function Get-MozaPacket($selection){
 $data=@($selection|Sort-Object Id|ForEach-Object {$_.Data})
 if($data.Count -gt 3){throw 'Выберите до трёх профилей за раз'}
 if(!$data.Count){throw 'Выберите пресеты MOZA'}
 $packet=[Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(($data -join ',')))
 if($packet.Length -gt 7200){throw 'Пакет слишком большой. Выберите до трёх пресетов за раз.'}
 $packet
}
function Get-MozaPlan($root,$packet){
 $catalog=@(Get-MozaCatalog $root)
 $seen=@{}
 foreach($part in [Text.Encoding]::ASCII.GetString([Convert]::FromBase64String($packet)).Split(',')){
  $p=Read-MozaPreset ([Convert]::FromBase64String($part))
  if($seen[$p.Id] -or $seen[$p.Title]){throw 'Повторяющийся профиль'}
  $seen[$p.Id]=$seen[$p.Title]=$true
  $dir=Join-Path $root $p.Kind
  Assert-MozaPath $dir
  $path=Join-Path $dir ($p.Id+'.mzpreset')
  $before=''
  $verb='Добавить'
  if(@($catalog|Where-Object {$_.Title -eq $p.Title -and $_.Id -ne $p.Id}).Count){throw "Есть одноимённый профиль с другим ID — $($p.Title)"}
  if(Test-Path -LiteralPath $path){
   Assert-MozaPath $path
   $old=$catalog|Where-Object Id -eq $p.Id
   if(!$old -or $old.Model -ne $p.Model -or $old.Kind -ne $p.Kind){throw 'Конфликт с другим или заводским профилем'}
   $before=$old.Data
   if($before -ceq $p.Data){continue}
   $verb='Обновить'
  }
  [pscustomobject]@{Path=$path;Before=$before;After=$p.Data;Label="$verb $($p.Title)"}
 }
}
function Write-MozaPlan($root,$plan){
 if(!$plan.Count){throw 'Нет изменений'}
 $backup=Join-Path (Split-Path $root) ('SIMRACE-Backups\'+[guid]::NewGuid().ToString('N'))
 $parent=Split-Path $backup
 if(Test-Path -LiteralPath $parent){Assert-MozaPath $parent}
 [void][IO.Directory]::CreateDirectory($backup)
 Assert-MozaPath $backup
 $done=@()
 try{
  foreach($item in $plan){
   $path=$item.Path
   Assert-MozaPath (Split-Path $path)
   $copy=Join-Path $backup (Split-Path $path -Leaf)
   $tmp=Join-Path $backup 'pending.tmp'
   [IO.File]::WriteAllBytes($tmp,[Convert]::FromBase64String($item.After))
   if($item.Before){
    Assert-MozaPath $path
    if([Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) -cne $item.Before){throw 'Файл изменился. Повторите сравнение'}
    [IO.File]::Replace($tmp,$path,$copy)
   }else{[IO.File]::Move($tmp,$path)}
   $done+=$item
  }
 }catch{
  $reason=$_.Exception.Message
  foreach($item in $done){
   $path=$item.Path
   Assert-MozaPath $path
   if([Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) -cne $item.After){throw "Конфликт. Проверьте копии в $backup"}
   if($item.Before){[IO.File]::Copy((Join-Path $backup (Split-Path $path -Leaf)),$path,$true)}else{[IO.File]::Delete($path)}
  }
  throw $reason
 }
}
