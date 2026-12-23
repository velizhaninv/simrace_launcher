# Authenticated, one-shot maintenance requests. Paths and file lists never come from the network.
function Get-ControlText($r) {
 "$($r.target)|$($r.id)|$($r.until)|$($r.mode)|$($r.preview)|$($r.choice)|$($r.payload)"
}
function Test-ControlRequest($r) {
 try{
  if($r.target -cne [Environment]::MachineName -or $r.id -cnotmatch '^[a-f0-9]{32}$' -or
    $r.mode -cnotmatch '^(scan|clean|settings|apply|collect|rollback|netbird13|birdlogin13|birdenroll13)$' -or $r.preview -cnotmatch '^([a-f0-9]{32})?$' -or
    $r.choice -cnotmatch '^[a-zA-Z0-9,]{0,80}$' -or $r.payload -cnotmatch '^[A-Za-z0-9+/=]{0,7200}$' -or
    $r.until -notmatch '^\d{18}$'){return $false}
  $now=[datetime]::UtcNow
  if([long]$r.until -lt $now.Ticks -or [long]$r.until -gt $now.AddSeconds(90).Ticks){return $false}
  $cert=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String([IO.File]::ReadAllText("$PSScriptRoot\ControlPublic.txt")))
  $key=[Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPublicKey($cert)
  try{return $key.VerifyData([Text.Encoding]::UTF8.GetBytes((Get-ControlText $r)),[Convert]::FromBase64String($r.signature),[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1)}
  finally{$key.Dispose();$cert.Dispose()}
 }catch{return $false}
}
function Get-ControlVolumes {
 foreach($drive in [IO.DriveInfo]::GetDrives()){
  try{
   if($drive.DriveType -eq 'Fixed' -and $drive.IsReady -and $drive.TotalSize -gt 0){
    [pscustomobject]@{drive=$drive.Name.Substring(0,2);free=$drive.AvailableFreeSpace;total=$drive.TotalSize}
   }
  }catch{continue}
 }
}
function Get-ControlLibraries {
 $roots=@()
 $letters=@(Get-ControlVolumes|ForEach-Object {$_.drive})
 foreach($letter in $letters){$roots+="$letter\SteamLibrary";$roots+="$letter\Steam";$roots+="$letter\Program Files (x86)\Steam"}
 $steam=(Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
 if($steam){$roots+=$steam.Replace('/','\')}
 $paths=@($roots)
 foreach($root in $roots|Sort-Object -Unique){
  if($root -notmatch '^[A-Za-z]:\\' -or $root.Substring(0,2) -notin $letters){continue}
  foreach($line in Get-Content -LiteralPath "$root\steamapps\libraryfolders.vdf" -Encoding UTF8 -ErrorAction SilentlyContinue){
   if($line -match '^\s*"path"\s+"([^"]+)"'){$paths+=$Matches[1].Replace('\\','\')}
  }
 }
 foreach($path in $paths|Sort-Object -Unique){
  if($path -match '^[A-Za-z]:\\' -and $path.Substring(0,2) -in $letters -and [IO.Directory]::Exists("$path\steamapps\common")){"$path\steamapps"}
 }
}
function Get-ControlGames($libraries){
 foreach($lib in $libraries){
  $ids=@{}
  foreach($manifest in Get-ChildItem -LiteralPath $lib -Filter 'appmanifest_*.acf' -File -ErrorAction SilentlyContinue){
   if($manifest.BaseName -notmatch '^appmanifest_(\d+)$'){continue}
   $id=$Matches[1]
   foreach($line in Get-Content -LiteralPath $manifest.FullName -Encoding UTF8 -ErrorAction SilentlyContinue){
    if($line -match '^\s*"installdir"\s+"([^"]+)"'){$ids[$Matches[1]]=$id;break}
   }
  }
  foreach($folder in Get-ChildItem -LiteralPath "$lib\common" -Directory -ErrorAction SilentlyContinue){
   if($folder.Name -match 'iracing' -or $ids[$folder.Name] -eq '266410'){continue}
   $size=[DiskUsage]::Measure($folder.FullName)
   [pscustomobject]@{drive=$lib.Substring(0,2);name=$folder.Name.Substring(0,[Math]::Min(60,$folder.Name.Length));appId=$ids[$folder.Name];bytes=$size[0]}
  }
 }
}
function Get-ControlSets {
 $local=[Environment]::GetFolderPath('LocalApplicationData')
 $docs=[Environment]::GetFolderPath('MyDocuments')
 $steam="${env:ProgramFiles(x86)}\Steam\steamapps"
 [CleanSet]::new('gpu',"$local\NVIDIA\DXCache",'cache')
 [CleanSet]::new('dx',"$local\D3DSCache",'cache')
 [CleanSet]::new('ets',"$docs\Euro Truck Simulator 2\cache",'cache')
 [CleanSet]::new('steam',"$steam\shadercache",'cache')
 [CleanSet]::new('temp',"$local\Temp",'temp')
 [CleanSet]::new('bin',"$env:SystemDrive\",'bin')
 [CleanSet]::new('ac',"$docs\Assetto Corsa\replay",'.acreplay')
 [CleanSet]::new('acc',"$docs\Assetto Corsa Competizione\Replay",'.rpy')
 [CleanSet]::new('lmu',"$steam\common\Le Mans Ultimate\UserData\Replays",'.vcr')
}
function Get-BirdLoginUrl([string]$line){
 if($line -cmatch '^\s*(https://[^\s"]+)'){
  $uri=[uri]$Matches[1]
  if(!$uri.UserInfo -and $uri.IsDefaultPort -and $uri.IdnHost -match '^(?:[a-z0-9-]+\.)*netbird\.io$'){return $uri.AbsoluteUri}
  throw 'Неизвестный адрес входа NetBird'
 }
}
function Start-BirdPrivateLogin($dir){
 $edge=@(foreach($baseDir in [Environment]::GetFolderPath('ProgramFilesX86'),$env:ProgramFiles){
  if($baseDir -and [IO.File]::Exists("$baseDir\Microsoft\Edge\Application\msedge.exe")){"$baseDir\Microsoft\Edge\Application\msedge.exe"}
 })|Select-Object -First 1
 if(!$edge){throw 'Не найден Microsoft Edge'}
 $p=[Diagnostics.Process]::new()
 $p.StartInfo.FileName=Join-Path $dir 'netbird.exe'
 $p.StartInfo.Arguments='up --no-browser'
 $p.StartInfo.WorkingDirectory=$dir
 $p.StartInfo.UseShellExecute=$false
 $p.StartInfo.CreateNoWindow=$true
 $p.StartInfo.RedirectStandardOutput=$true
 $p.StartInfo.RedirectStandardError=$true
 $started=$false
 try{
  $started=$p.Start()
  $streams=@($p.StandardOutput,$p.StandardError)
  $reads=@($streams[0].ReadLineAsync(),$streams[1].ReadLineAsync())
  $deadline=[datetime]::UtcNow.AddSeconds(35)
  $opened=$false
  while([datetime]::UtcNow -lt $deadline){
   foreach($i in 0,1){
    if(!$reads[$i] -or !$reads[$i].IsCompleted){continue}
    $line=$reads[$i].Result
    if($null -eq $line){$reads[$i]=$null;continue}
    $reads[$i]=$streams[$i].ReadLineAsync()
    if(!$opened){
     $url=Get-BirdLoginUrl $line
     if($url){
      Start-Process -FilePath $edge -ArgumentList ('--inprivate --new-window "'+$url+'"') -WindowStyle Normal -ErrorAction Stop
      $opened=$true
      $deadline=[datetime]::UtcNow.AddSeconds(160)
     }
    }
   }
   if(!$reads[0] -and !$reads[1]){break}
   Start-Sleep -Milliseconds 100
  }
  if(!$p.WaitForExit(1000) -or $p.ExitCode -ne 0){throw 'Не удалось завершить вход NetBird на №13'}
  return @{message='NetBird подключён. Закройте все окна InPrivate на №13.'}
 }catch{throw 'Не удалось завершить приватный вход NetBird на №13'}
 finally{
  if($started -and !$p.HasExited){$p.Kill()}
  $p.Dispose()
 }
}
function Invoke-ControlWork($r,$store){
 $ErrorActionPreference='Stop'
 if($r.mode -ceq 'birdlogin13'){
  if($env:COMPUTERNAME -cne 'SIMRACE-13' -or $r.target -cne 'SIMRACE-13' -or $r.payload -or $r.choice -or $r.preview){throw 'Вход доступен только на №13'}
  $dir=Join-Path $env:ProgramFiles 'NetBird'
  foreach($name in 'netbird.exe','netbird-ui.exe'){
   $sig=Get-AuthenticodeSignature -LiteralPath (Join-Path $dir $name)
   if($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '^CN=NetBird GmbH,'){throw "Проверьте подпись $name"}
  }
  $session=[Diagnostics.Process]::GetCurrentProcess().SessionId
  if(!$session){throw 'Нужен рабочий стол'}
  if(!(Get-Process -Name netbird-ui -ErrorAction SilentlyContinue|Where-Object SessionId -eq $session)){
   Start-Process -FilePath "$dir\netbird-ui.exe" -WorkingDirectory $dir -WindowStyle Normal
  }
  return Start-BirdPrivateLogin $dir
 }
 if($r.mode -in 'clean','apply'){
  if(!$store.id -or $store.id -cne $r.preview -or $store.expiry -lt (Get-Date)){throw 'Повторите анализ'}
  $store.id=''
  if(Test-Path "$env:windir\System32\uwfmgr.exe"){
   $filter=Get-CimInstance -Namespace 'root\standardcimv2\embedded' -ClassName UWF_Filter -OperationTimeoutSec 5
   if($null -eq $filter.CurrentEnabled -or $filter.CurrentEnabled){throw 'Проверьте UWF'}
  }
  if(Get-Process -Name acs,acs_x86,AssettoCorsa,AC2-Win64-Shipping,eurotrucks2,iRacingSim64DX11,LeMansUltimate,'Le Mans Ultimate',AssettoCorsaEVO -ErrorAction SilentlyContinue){throw 'Игра запущена'}
  if($r.mode -eq 'clean' -and $store.kind -eq 'scan'){
   $keys=@($r.choice.Split(',')|Sort-Object -Unique)
   $selected=@($store.items|Where-Object {$_.Title -cin $keys})
   if(!$selected.Count -or $selected.Count -ne $keys.Count){throw 'Выбор устарел'}
   $out=[CleanSet]::Run($selected,$true).GetAwaiter().GetResult()
   return @{message="Удалено $($out[0]), пропущено $($out[2])";removed=$out[1]}
  }
  if($r.mode -eq 'apply' -and (($store.kind -eq 'settings' -and $r.choice -ceq $store.game) -or ($store.kind -eq 'rollback' -and $r.choice -ceq ("undo"+$store.game)))){
   if($store.game -ceq 'MOZA'){
    . "$PSScriptRoot\Moza.ps1"
    $root=Get-MozaDestination
    $plan=@(Get-MozaPlan $root $store.packet)
    if(($plan|ConvertTo-Json -Compress) -cne ($store.plan|ConvertTo-Json -Compress)){throw 'Профили изменились. Сравните заново'}
    Write-MozaPlan $root $plan
    return @{message="Скопировано профилей: $($plan.Count). Перезапустите Pit House."}
   }
   . "$PSScriptRoot\ServiceEngine.ps1"
   if($store.game -in 'Server','ServerAdd'){
    $ac=Find-AcInstallation
    Assert-AcCmClosed $ac.CmPath
    foreach($change in $store.plan){
     if(!$ac.PresetsRoot -or [IO.Path]::GetDirectoryName([IO.Path]::GetDirectoryName($change.Doc.Path)) -ine $ac.PresetsRoot.TrimEnd('\') -or [IO.Path]::GetFileName($change.Doc.Path) -ine 'server_cfg.ini'){throw 'Изменилась папка пресетов AC'}
    }
    Commit-Changes $store.plan
    return @{message="Обновлено названий серверов: $($store.plan.Count)"}
   }
   if($store.game -eq 'Graphics' -and $store.kind -eq 'settings'){
    $current=@(Plan-Graphics $store.packet (Find-AcInstallation).GameRoot)
    if(($current.After -join ',') -cne ($store.plan.After -join ',')){throw 'Настройки изменились. Сравните заново'}
   }
   Commit-Changes $store.plan
   return @{message="Применено файлов: $($store.plan.Count)"}
  }
  throw 'Другая операция'
 }
 $store.Clear()
 $result=@{}
 if($r.mode -eq 'scan'){
  if(!('CleanSet' -as [type])){Add-Type -Path "$PSScriptRoot\CleanSet.cs"}
  if(!('DiskUsage' -as [type])){Add-Type -Path "$PSScriptRoot\DiskUsage.cs"}
  $store.items=@(Get-ControlSets)
  $null=[CleanSet]::Run($store.items,$false).GetAwaiter().GetResult()
  $sizes=@{};$skip=0
  foreach($item in $store.items){$sizes[$item.Title]=$item.Bytes;$skip+=$item.Skipped}
  $result.sizes=$sizes
  $result.message="Анализ готов. Пропущено: $skip"
  $libs=@(Get-ControlLibraries)
  $result.libraryScan=$libs.Count -gt 0
  $result.games=@(Get-ControlGames $libs|Sort-Object bytes -Descending|Select-Object -First 100)
 }elseif($r.mode -eq 'collect'){
  . "$PSScriptRoot\ServiceEngine.ps1"
  if($r.choice -ceq 'HUD'){
   if([Environment]::MachineName -ne 'SIMRACE-14'){throw 'Источник HUD — SIMRACE-14'}
   $hud=Export-ClubHud
   if($hud.Length -gt 7200){throw 'Превышен размер пакета HUD'}
   return @{message='HUD AC • четыре раскладки';bundle=$hud}
  }
  $requested=@($r.choice.Split(',')|Select-Object -Unique)
  if(!$requested.Count -or @($requested|Where-Object {$_ -cnotin 'AC','ACC','ETS'}).Count){throw 'Неизвестная игра'}
  $collected=@{};$failed=@()
  foreach($g in $requested){
   try{
    if($g -eq 'ETS'){
     $profiles=@(Get-EtsProfiles)
     if($profiles.Count -ne 1){throw 'Выберите профиль в локальном Service'}
     $script:etsPath=$profiles[0].FullName
    }
    Assert-Quiet @($g) $false
    $values=@{}
    foreach($f in Resolve-Game $g){
     $null=$f.Fields.Apply($f.Fields.Values)
     $values[$f.Id]=$f.Fields.Values
    }
    $collected[$g]=$values
   }catch{$failed+=$g}
  }
  if(!$collected.Count){throw "Нет совместимых настроек: $failed. Закройте игры и проверьте профили."}
  $encoded=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($collected|ConvertTo-Json -Compress -Depth 8)))
  if($encoded.Length -gt 22000){throw 'Выберите меньше игр'}
  return @{message="Собрано: $($collected.Keys -join ', '). $(if($failed.Count){"Пропущено: $failed"})";bundle=$encoded}
 }elseif($r.mode -eq 'rollback'){
  . "$PSScriptRoot\ServiceEngine.ps1"
  if(![IO.Directory]::Exists($vault)){throw 'Копий пока нет'}
  Assert-AcPlainPath $vault
  $copy=Get-ChildItem -LiteralPath $vault -Directory | Where-Object {
   $_.Name -cmatch '^\d{8}-\d{9}_(AC|ACC|ETS|HUD|CARFFB|Graphics|Server)_[a-f0-9]{6}$' -and $_.Name.Split('_')[1] -ceq $r.choice -and [IO.File]::Exists((Join-Path $_.FullName 'index.sim'))
  }|Sort-Object Name -Descending|Select-Object -First 1
  if(!$copy){throw 'Нет отдельной копии этой игры'}
  Assert-AcPlainPath $copy.FullName
  $index=Read-Record (Join-Path $copy.FullName 'index.sim')
  if(@($index.Rows|Where-Object {$_.Game -cne $r.choice}).Count){throw 'Копия содержит другие игры'}
  $store.plan=@(Plan-Restore $copy.FullName)
  $store.game=$r.choice
  $result.message="Откат $($copy.CreationTime.ToString('dd.MM HH:mm')) • файлов: $($store.plan.Count)"
  $result.changes=@($store.plan|ForEach-Object {$_.Label})
 }elseif($r.mode -eq 'settings' -and $r.choice -cin 'Server','ServerAdd'){
  if($r.payload){throw 'Для названий серверов файл не нужен'}
  . "$PSScriptRoot\ServiceEngine.ps1"
  $ac=Find-AcInstallation
  if(!$ac.PresetsRoot){throw 'Не найдена папка пресетов AC'}
  $store.game=$r.choice
  $store.plan=@(Plan-ClubServers $ac.PresetsRoot ($r.choice -ceq 'ServerAdd'))
  $result.changes=@($store.plan|ForEach-Object {$_.Label})
  $result.message=if($store.plan.Count){"ПК №$(Get-AcComputerNumber) • переименовать $($store.plan.Count). См. «Подробности»"}else{'Нет названий для изменения'}
 }elseif($r.mode -eq 'settings' -and $r.choice -ceq 'Graphics'){
  . "$PSScriptRoot\ServiceEngine.ps1"
  Assert-Quiet Graphics $false
  $store.game='Graphics';$store.packet=$r.payload
  $store.plan=@(Plan-Graphics $r.payload (Find-AcInstallation).GameRoot)
  $result.changes=@($store.plan|ForEach-Object {$_.Label})
  $result.message="Графика • различий в файлах: $($store.plan.Count)"
 }elseif($r.mode -eq 'settings' -and $r.choice -ceq 'MOZA'){
  . "$PSScriptRoot\Moza.ps1"
  $root=Get-MozaDestination
  $store.game='MOZA';$store.packet=$r.payload
  $store.plan=@(Get-MozaPlan $root $r.payload)
  $result.changes=@($store.plan|ForEach-Object {$_.Label})
  $result.message=if($store.plan.Count){$result.changes -join ' · '}else{'Пресеты уже совпадают'}
 }elseif($r.mode -eq 'settings' -and $r.choice -cin 'HUD','CARFFB'){
  . "$PSScriptRoot\ServiceEngine.ps1"
  $store.game=$r.choice
  if($r.choice -eq 'HUD'){
   $store.plan=@(Plan-ClubHud $r.payload)
   $result.message="HUD • изменится файлов: $($store.plan.Count)"
  }else{
   if($r.payload){throw 'Для сброса FFB не нужен файл'}
   $store.plan=@(Plan-CarFFB)
   $result.message=if($store.plan.Count){$store.plan[0].Label}else{'FFB • нет отличий от 100%'}
  }
  $result.changes=@($store.plan|ForEach-Object {$_.Label})
 }elseif($r.mode -eq 'settings'){
  if($r.choice -cnotin 'AC','ACC','ETS'){throw 'Неизвестная игра'}
  . "$PSScriptRoot\ServiceEngine.ps1"
  $g=$r.choice
  if($g -eq 'ETS'){
   $profiles=@(Get-EtsProfiles)
   if($profiles.Count -ne 1){throw 'Для нескольких профилей ETS2 используйте локальный Service'}
   $script:etsPath=$profiles[0].FullName
  }
  $values=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($r.payload))|ConvertFrom-Json
  $pack=Join-Path $env:TEMP ("sr-"+[guid]::NewGuid().ToString('N')+'.sim')
  try{
   Save-Record $pack @{Version=1;Data=@{$g=@{Values=$values}}}
   $store.plan=@(Plan-Games @($g))
  }finally{if([IO.File]::Exists($pack)){[IO.File]::Delete($pack)}}
  $store.game=$g
  $result.message="Изменится файлов: $($store.plan.Count)"
  $result.changes=@($store.plan|ForEach-Object {$_.Label})
 }else{throw 'Неизвестная команда'}
 $store.id=$r.id;$store.kind=$r.mode;$store.expiry=(Get-Date).AddMinutes(10)
 $result.preview=$r.id
 return $result
}

function Update-ControlWorker($command){
 if($script:controlWorker){
  if(!$script:controlWorker.async.IsCompleted){return}
  $wJob=$script:controlWorker
  try{
   $data=@($wJob.ps.EndInvoke($wJob.async))[-1]
   if(!$data.message){throw 'Операция не вернула результат'}
   $data.id=$wJob.id;$data.state='done'
   $script:controlReport=$data
  }catch{$script:controlReport=@{id=$wJob.id;state='error';message=$_.Exception.Message}}
  finally{$wJob.ps.Dispose();$script:controlWorker=$null}
  Write-Log "Control $($wJob.id) $($script:controlReport.state) $($script:controlReport.message)"
 }
 if(!$command -or $command.id -eq $script:controlReport.id -or !(Test-ControlRequest $command)){return}
 $script:controlReport=@{id=$command.id;state='error';message='Кокпит занят'}
 if($script:TimerState -ne 'idle' -or $script:Session -or $script:SweepApp -or $script:SteamMaintenance -or $script:RemoteSessionEnd){return}
 if($command.mode -ceq 'birdlogin13' -and !$script:ServiceMode){$script:controlReport.message='Сначала сверните лаунчер №13';return}
 if(!$script:controlStore){$script:controlStore=@{ready=$true}}
 $p=[powershell]::Create()
 [void]$p.AddScript({
  param($file,$r,$store)
  $ErrorActionPreference='Stop'
  . $file
  Invoke-ControlWork $r $store
 }).AddArgument("$PSScriptRoot\Maintenance.ps1").AddArgument($command).AddArgument($script:controlStore)
 $script:controlWorker=@{ps=$p;async=$p.BeginInvoke();id=$command.id;writing=($command.mode -in 'apply','clean')}
 $script:controlReport=@{id=$command.id;state='running';message='Выполняется'}
}
