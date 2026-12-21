# One built-in track, ordered bytes only. Paths and digests come from the installed package.
function Resolve-TrackLibrary($candidates){
  $matchesFound=@($(foreach($dir in $candidates){
  if(!$dir -or $dir -notmatch '^[A-Za-z]:\\' -or $dir -match '(?:^|\\)\.\.(?:\\|$)'){continue}
  $game=[IO.Path]::GetFullPath($dir).TrimEnd('\')
  if([IO.Path]::GetFileName($game) -ine 'assettocorsa'){continue}
  if(![IO.File]::Exists("$game\acs.exe") -or ![IO.Directory]::Exists("$game\content\tracks")){continue}
  "$game\content\tracks"
 })|Sort-Object -Unique)
 if(!$matchesFound.Count){throw 'Assetto Corsa не найдена в библиотеках Steam'}
 if($matchesFound.Count -gt 1){throw 'Найдено несколько установок Assetto Corsa'}
 Assert-SochiDirectory $matchesFound[0]
 $matchesFound[0]
}
function Get-SochiRoot {
 $roots=@()
 $steam=@()
 $drives=@([IO.DriveInfo]::GetDrives()|Where-Object {$_.DriveType -eq 'Fixed' -and $_.IsReady}|ForEach-Object {$_.Name.Substring(0,2)})
 foreach($letter in $drives){
  $steam+="$letter\SteamLibrary","$letter\Steam","$letter\Program Files (x86)\Steam","$letter\Program Files\Steam","$letter\Games\Steam","$letter\Games\SteamLibrary",$letter
  $roots+="$letter\assettocorsa","$letter\Games\assettocorsa"
 }
 foreach($key in 'HKLM:\SOFTWARE','HKLM:\SOFTWARE\WOW6432Node'){
  $ac=(Get-ItemProperty -LiteralPath "$key\Microsoft\Windows\CurrentVersion\Uninstall\Steam App 244210" -ErrorAction SilentlyContinue).InstallLocation
  if($ac){$roots+=$ac.Replace('/','\')}
  $install=(Get-ItemProperty -LiteralPath "$key\Valve\Steam" -ErrorAction SilentlyContinue).InstallPath
  if($install){$steam+=$install.Replace('/','\')}
 }
 $libraries=@($steam)
 foreach($path in $steam|Sort-Object -Unique){
  if($path -notmatch '^[A-Za-z]:' -or $path.Substring(0,2) -notin $drives){continue}
  $vdf="$path\steamapps\libraryfolders.vdf"
  if(![IO.File]::Exists($vdf)){continue}
  foreach($line in [IO.File]::ReadLines($vdf)){
   if($line -match '^\s*"path"\s+"([^"]+)"'){$libraries+=$Matches[1].Replace('\\','\').Replace('/','\')}
  }
 }
 foreach($lib in $libraries|Sort-Object -Unique){$roots+="$lib\steamapps\common\assettocorsa"}
 $local=@($roots|Where-Object {$_ -match '^[A-Za-z]:\\' -and $_.Substring(0,2) -in $drives})
 Resolve-TrackLibrary $local
}
function Get-SochiManifest {
 $list=(Get-Content -LiteralPath "$PSScriptRoot\Sochi.files.json" -Raw -Encoding UTF8|ConvertFrom-Json)
 if($list.Count -ne 11 -or ($list|Measure-Object -Property size -Sum).Sum -ne 48136522){throw 'Неверный каталог трассы'}
 foreach($f in $list){
  if($f.name -notmatch '^(?:(?:extension|data|ui)\\)?[a-z0-9_ ]+\.(?:json|kn5|png|dds|ini)$' -or $f.size -le 0 -or $f.sha256 -notmatch '^[A-F0-9]{64}$'){throw 'Неверный файл трассы'}
  $f
 }
}
function Assert-SochiDirectory($path){
 $dir=Get-Item -LiteralPath $path -Force -ErrorAction Stop
 if(!$dir.PSIsContainer){throw 'Нет каталога трасс'}
 while($dir){
  if($dir.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Ссылки в пути трассы не поддерживаются'}
  $dir=$dir.Parent
 }
}
function Test-SochiInstall($root,$manifest){
 Assert-SochiDirectory $root
 $dest=Join-Path $root 'sochi drift challenge 2021'
 if(!(Test-Path -LiteralPath $dest -ErrorAction Stop)){return $false}
 Assert-SochiDirectory $dest
 foreach($file in $manifest){
  $path=Join-Path $dest $file.name
  Assert-SochiDirectory ([IO.Path]::GetDirectoryName($path))
  $item=Get-Item -LiteralPath $path -Force -ErrorAction Stop
  if(($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Length -ne $file.size -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -cne $file.sha256){throw "Другая копия Сочи. Оставлена без изменений • $($file.name)"}
 }
 return $true
}
function Assert-SochiIdle {
 if(Get-Process -Name acs,acs_x86,AssettoCorsa,acServer,AssettoServer -ErrorAction SilentlyContinue){throw 'Закройте игру или сервер AC'}
 if(Test-Path "$env:windir\System32\uwfmgr.exe"){
  $filter=Get-CimInstance -Namespace root\standardcimv2\embedded -ClassName UWF_Filter -OperationTimeoutSec 4 -ErrorAction Stop
  if($null -eq $filter.CurrentEnabled -or $filter.CurrentEnabled -or $filter.NextEnabled){throw 'Проверьте UWF'}
 }
}
function Install-SochiStream($root,$manifest,$stream){
 Assert-SochiIdle
 Assert-SochiDirectory $root
 $dest=Join-Path $root 'sochi drift challenge 2021'
 if(Test-Path -LiteralPath $dest){throw 'Папка уже существует'}
 $stage=Join-Path $root ('.sr-sochi-'+[guid]::NewGuid().ToString('N'))
 [void][IO.Directory]::CreateDirectory($stage)
 $timer=[Diagnostics.Stopwatch]::StartNew()
 try{
  foreach($file in $manifest){
   $buf=[byte[]]::new([int]$file.size)
   $at=0
   while($at -lt $buf.Length){
    if($timer.Elapsed.TotalSeconds -gt 120){throw 'Истекло время передачи'}
    $n=$stream.Read($buf,$at,$buf.Length-$at)
    if(!$n){throw 'Передача прервана'}
    $at+=$n
   }
   $hash=[Security.Cryptography.SHA256]::Create()
   try{$actual=[BitConverter]::ToString($hash.ComputeHash($buf)).Replace('-','')}finally{$hash.Dispose()}
   if($actual -cne $file.sha256){throw "Не совпадает файл $($file.name)"}
   $out=Join-Path $stage $file.name
   $parent=[IO.Path]::GetDirectoryName($out)
   [void][IO.Directory]::CreateDirectory($parent)
   Assert-SochiDirectory $parent
   $handle=[IO.File]::Open($out,'CreateNew','Write','None')
   try{$handle.Write($buf,0,$buf.Length)}finally{$handle.Dispose()}
  }
  Assert-SochiIdle
  Assert-SochiDirectory $stage
  [IO.Directory]::Move($stage,$dest)
 }finally{
  if([IO.Directory]::Exists($stage)){
   Assert-SochiDirectory $stage
   if([IO.Path]::GetDirectoryName($stage) -eq $root -and [IO.Path]::GetFileName($stage) -match '^\.sr-sochi-[0-9a-f]{32}$'){
    foreach($file in $manifest){
     $out=Join-Path $stage $file.name
     if([IO.File]::Exists($out)){Assert-SochiDirectory ([IO.Path]::GetDirectoryName($out));[IO.File]::Delete($out)}
    }
    foreach($folder in 'data','extension','ui',''){
     $dir=if($folder){Join-Path $stage $folder}else{$stage}
     if([IO.Directory]::Exists($dir)){[IO.Directory]::Delete($dir,$false)}
    }
   }
  }
 }
}
function Receive-Sochi($client,$check){
 $ErrorActionPreference='Stop'
 try{
  $client.ReceiveTimeout=12000
  $stream=$client.GetStream()
  $w=[IO.StreamWriter]::new($stream,[Text.UTF8Encoding]::new($false),1024,$true)
  $w.AutoFlush=$true
  $root=Get-SochiRoot
  $manifest=@(Get-SochiManifest)
  if(Test-SochiInstall $root $manifest){$msg='installed'}
  elseif($check){$msg='missing'}
  else{
   Assert-SochiIdle
   $w.WriteLine('ready')
   Install-SochiStream $root $manifest $stream
   $msg='installed'
  }
  $w.WriteLine($msg)
  return $msg
 }catch{
  $msg=$_.Exception.Message
  try{$w.WriteLine("error $msg")}catch{}
  return $msg
 }finally{$client.Close()}
}
function Send-Sochi($pc,$ip,[switch]$CheckOnly){
 $ErrorActionPreference='Stop'
 if($env:COMPUTERNAME -ne 'SIMRACE-14' -or $pc -notmatch '^SIMRACE-([1-9]|1[0-3])$' -or $ip -notmatch '^192\.168\.1\.\d{1,3}$'){throw 'Требуется локальная сеть SIMRACE'}
 $client=[Net.Sockets.TcpClient]::new()
 try{
  if(!$client.ConnectAsync([string]$ip,47615).Wait(3000)){throw 'Нет ответа'}
  $client.ReceiveTimeout=30000;$client.SendTimeout=20000
  $stream=$client.GetStream()
  $w=[IO.StreamWriter]::new($stream,[Text.UTF8Encoding]::new($false),1024,$true)
  $w.AutoFlush=$true
  $reader=[IO.StreamReader]::new($stream)
  $w.WriteLine((@{action='sochi-2021';target=$pc;check=[bool]$CheckOnly}|ConvertTo-Json -Compress))
  $answer=$reader.ReadLine()
  if($answer -ceq 'ready' -and !$CheckOnly){
   $src=Join-Path (Get-SochiRoot) 'sochi drift challenge 2021'
   foreach($file in Get-SochiManifest){
    $path=Join-Path $src $file.name
    $inputFile=[IO.File]::OpenRead($path)
    try{
     if($inputFile.Length -ne $file.size -or (Get-FileHash -InputStream $inputFile).Hash -cne $file.sha256){throw 'Исходная трасса изменилась'}
     $inputFile.Position=0;$inputFile.CopyTo($stream)
    }finally{$inputFile.Dispose()}
   }
   $answer=$reader.ReadLine()
  }
  if($answer -notin 'installed','missing'){throw "Агент не подтвердил операцию. $answer"}
  return $answer
 }finally{$client.Close()}
}
