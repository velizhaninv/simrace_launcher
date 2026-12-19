# Authenticated, one-shot maintenance requests. Paths and file lists never come from the network.
function Get-ControlText($r) {
 "$($r.target)|$($r.id)|$($r.until)|$($r.mode)|$($r.preview)|$($r.choice)|$($r.payload)"
}
function Test-ControlRequest($r) {
 try{
  if($r.target -cne [Environment]::MachineName -or $r.id -cnotmatch '^[a-f0-9]{32}$' -or
    $r.mode -cnotmatch '^(scan|clean|settings|apply)$' -or $r.preview -cnotmatch '^([a-f0-9]{32})?$' -or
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
 [CleanSet]::new('ir',"$docs\iRacing\replay",'.rpy')
 [CleanSet]::new('lmu',"$steam\common\Le Mans Ultimate\UserData\Replays",'.vcr')
}
function Invoke-ControlWork($r,$store){
 $ErrorActionPreference='Stop'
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
  if($r.mode -eq 'apply' -and $store.kind -eq 'settings' -and $r.choice -ceq $store.game){
   . "$PSScriptRoot\ServiceEngine.ps1"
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
  $dir="${env:ProgramFiles(x86)}\Steam\steamapps\common"
  $result.games=@(Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue|Select-Object -First 60|ForEach-Object {
   $size=[DiskUsage]::Measure($_.FullName)
   [pscustomobject]@{name=$_.Name.Substring(0,[Math]::Min(60,$_.Name.Length));bytes=$size[0]}
  }|Sort-Object bytes -Descending|Select-Object -First 20)
 }elseif($r.mode -eq 'settings'){
  if($r.choice -cnotin 'AC','ACC','ETS','IR'){throw 'Неизвестная игра'}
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
