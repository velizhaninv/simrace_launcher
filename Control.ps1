#requires -Version 5.1
param([switch]$Elevated,[switch]$Check)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework
try{
 . "$PSScriptRoot\GuestDialog.ps1"
 $playerConfig=Get-Content "$PSScriptRoot\apps.json" -Raw -Encoding UTF8|ConvertFrom-Json
 $club=$playerConfig.club
 if(!$Check){
  if([Environment]::MachineName -ne $club.adminComputer -or $club.adminComputer -ne 'SIMRACE-14'){throw 'Требуется SIMRACE-14'}
  if(!([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))){
   if($Elevated){throw 'Нужны права администратора'}
   Start-Process "$PSHOME\powershell.exe" -Verb RunAs -WindowStyle Hidden -ArgumentList "-NoProfile -STA -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Elevated"
   return
  }
 }
 . "$PSScriptRoot\CockpitNetwork.ps1"
 . "$PSScriptRoot\Maintenance.ps1"
 $win=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText("$PSScriptRoot\Control.xaml"))
 function View($name){$win.FindName($name)}
 function Get-ControlBusyLabel($v){
  if($v.session.game){return $v.session.game}
  if($v.session.active -or $v.gameRunning){return 'Занят'}
  if($v.startingSession -or $v.launchingGame -or $v.pendingLaunchId){return 'Запуск'}
  if($v.state -eq 'updating'){return 'Обновление'}
  if($v.busy -or $v.pending -or ($v.state -and $v.state -ne 'idle')){return 'Занят'}
 }
 function Notice($text){(View Status).Text=$text}
 function SizeText($n){if($null -eq $n){return '—'};if($n -lt 1GB){return ('{0:N0} МБ' -f ($n/1MB))};'{0:N1} ГБ' -f ($n/1GB)}
 $labels=[ordered]@{gpu='NVIDIA';dx='DirectX';ets='Кэш ETS2';steam='Кэш Steam';temp='Temp > 24 ч';bin='Корзина C:';ac='Реплеи AC';acc='ACC';lmu='LMU'}
 foreach($key in $labels.Keys){
  $box=[Windows.Controls.CheckBox]::new();$box.Content=$labels[$key];$box.Tag=$key;$box.Foreground='White';$box.Margin='4,4,12,4'
  [void](View Choices).Children.Add($box)
 }
 $rows=@(1..[int]$club.computers|ForEach-Object {
  [pscustomobject]@{PC="SIMRACE-$_";TrackIP='';MozaPacket='';ClockHint='';Mark=$false;Ready=$false;Free='—';Link='Опрос';Color='Silver';Uwf='—';Version='—';Amount='';Message='';Data=$null;WaitId='';Time=[datetime]::MinValue;Mode='';Game='';Bytes=0L;Last=[datetime]::MinValue;Info='';Volumes=@();Inventory=@();HasScan=$false;GameInfo=''}
 })
 (View Fleet).ItemsSource=$rows
 . "$PSScriptRoot\ServicePanel.ps1"
 $script:job=$null;$script:next=[datetime]::MinValue
 function ChosenKeys {foreach($b in (View Choices).Children){if($b.IsChecked){$b.Tag}}}
 function Recount {
  $keys=@(ChosenKeys);$sum=0L;$num=0
  foreach($row in $rows){
   $row.Bytes=0L
   if($row.Data.sizes){
    foreach($k in $keys){$row.Bytes+=[long]$row.Data.sizes.$k}
    $row.Amount="Очистка ≈ $(SizeText $row.Bytes)"
   }else{$row.Amount=''}
   if($row.Mark){$sum+=$row.Bytes;$num++}
  }
  (View Total).Text="Выбрано ПК: $num"+$(if((View Clean).Visibility -eq "Visible"){"    ·    ≈ $(SizeText $sum)"})
  (View Fleet).Items.Refresh()
 }
 function Start-ClubQuery($lines){
  if($script:job){throw 'Дождитесь окончания опроса'}
  $targets=if($lines.Count){@($lines.Keys)}else{$rows.PC}
  $p=[powershell]::Create()
  $address=if(Test-Path 'Z:\'){'Z:\SIMRACE\fleet-addresses.json'}else{"$env:ProgramData\SIMRACE\fleet-addresses.json"}
  [void]$p.AddScript($script:QueryScript).AddArgument(@($targets)).AddArgument(47615).AddArgument('{"action":"status"}').AddArgument('').AddArgument($lines).AddArgument($address).AddArgument("$PSScriptRoot\cockpit-networks.json").AddArgument($club.adminComputer).AddArgument($rows.Count)
  $script:job=@{ps=$p;handle=$p.BeginInvoke();sent=$lines}
  foreach($key in 'Refresh','Scan','Clean','Apply','Settings','Collect','Rollback','Undo','NetBird13','BirdLogin13','GraphicsDiff','GraphicsApply','MozaDiff','MozaApply','HudSave','HudDiff','HudApply','CarDiff','CarApply','ServerDiff','ServerApply'){(View $key).IsEnabled=$false}
 }
 function Finish-ClubQuery{
  $j=$script:job
  if(!$j -or !$j.handle.IsCompleted){return}
  try{
   $reply=@($j.ps.EndInvoke($j.handle))[-1]
   if(!$reply.Results){throw 'Ошибка опроса'}
   $online=0
   foreach($row in $rows){
    $name=$row.PC
    $v=$null
    try{$v=ConvertFrom-Json -InputObject $reply.Results[$name]}catch{}
    if($j.sent.Count){
     if($j.sent.ContainsKey($name)){
      if($v.ok -and $v.id -eq $row.WaitId){$row.Message='Принято'}
      elseif($v.error){$row.Message=if($v.error -eq 'Нет доступа или неверная подпись' -and $row.ClockHint){$row.ClockHint}else{$v.error};$row.WaitId=''}
      else{$row.Message='Нет подтверждения'}
     }
     continue
    }
    $row.Ready=$false;$row.Link='Нет ответа';$row.Color='Silver';$row.Volumes=@();$row.Free='—';$row.Uwf='—';$row.Version='—'
    if($row.WaitId -and (Get-Date) -gt $row.Time.AddMinutes(5)){$row.Message='Нет результата. Проверьте ПК';$row.WaitId=''}
    if(!$v.ok -or $v.computer -ne $name){continue}
    $row.ClockHint=''
    if($v.observedAt){
     try{
      $delta=([datetimeoffset]::Parse([string]$v.observedAt).UtcDateTime-[datetime]::UtcNow).TotalSeconds
      if($delta -gt 50 -or $delta -lt -30){$row.ClockHint="Проверьте часы ПК и №14 (разница около $([math]::Round([math]::Abs($delta))) с). Затем повторите запрос."}
     }catch{}
    }
    $row.TrackIP=[string](@($v.lanIps|Where-Object {$_ -match '^192\.168\.1\.\d+$'})|Select-Object -First 1)
    $online++;$row.Version=$v.version;$row.Free=SizeText $v.controlFree
    $row.Volumes=@(foreach($d in $v.controlVolumes){
     if($d.total -gt 0){
      $used=[math]::Round(100*(1-$d.free/$d.total))
      [pscustomobject]@{Label="$($d.drive)  $(SizeText $d.free) из $(SizeText $d.total) своб.";BarWidth=[double](2.23*$used);Tint=[Windows.Media.Brush]$(if($used -ge 90){'#FF856C'}else{'#68AFDA'})}
     }
    })
    if(!$row.Volumes.Count){$row.Volumes=@([pscustomobject]@{Label="C:  $($row.Free) свободно";BarWidth=[double]0;Tint=[Windows.Media.Brush]'Gray'})}
    if($v.uwfKnown){$row.Uwf=if($v.uwfNow){'Вкл'}else{'Выкл'}}
    $row.Link='Нет данных'
    $busyLabel=Get-ControlBusyLabel $v
    if($busyLabel){$row.Link=$busyLabel;$row.Color='#FFBC57'}
    elseif(!$v.controlReady){$row.Link='Обновить'}
    elseif($v.session.active -eq $false){$row.Ready=$true;$row.Link='Свободен';$row.Color='#66D4A0';$row.Last=Get-Date}
    $res=$v.controlResult
    if($row.Mode -eq 'netbird13' -and $row.WaitId -and $v.systemOperation.requestId -ceq $row.WaitId){
     $op=$v.systemOperation
     $res=@{id=$op.requestId;state='running';message='Установка NetBird…'}
     if($op.state -eq 'succeeded'){$res.state='done';$res.message='NetBird установлен. Войдите в сеть на №13.'}
     elseif($op.state -eq 'failed'){$res.state='error';$res.message=$op.error}
    }
    if($row.WaitId -and $res.id -ceq $row.WaitId){
     $row.Message=$res.message
     if($res.state -in 'done','error'){
      $row.WaitId=''
      if($res.state -eq 'done'){
       if($row.Mode -eq 'collect'){
        try{
         $dst=Save-ControlBundle $name $res $row.Game
         Notice "Сохранён эталон: $dst"
        }catch{$row.Message="Не сохранено: $_"}
       }
       $row.Data=$res
       if($row.Mode -eq 'scan'){$row.Inventory=@($res.games);$row.HasScan=[bool]$res.libraryScan;Update-GameCards}
       if($row.Mode -eq 'clean'){$row.Message+=" • $(SizeText $res.removed)"}
      }
      Save-ControlEvent $name $row.Mode $row.Message
     }
    }
   }
   if(!$j.sent.Count){(View Summary).Text="На связи  $online / $($rows.Count)     ·     Свободны для анализа  $(@($rows|Where-Object Ready).Count)     ·     $(Get-Date -Format HH:mm:ss)"}
   Recount
  }finally{
   $j.ps.Dispose();$script:job=$null
   foreach($key in 'Refresh','Scan','Clean','Apply','Settings','Collect','Rollback','Undo','NetBird13','BirdLogin13','GraphicsDiff','GraphicsApply','MozaDiff','MozaApply','HudSave','HudDiff','HudApply','CarDiff','CarApply','ServerDiff','ServerApply'){(View $key).IsEnabled=$true}
   $script:next=(Get-Date).AddSeconds($(if($j.sent.Count -or @($rows|Where-Object WaitId).Count){2}else{15}))
  }
 }
 function Send-Work($mode){
  Recount
  $targets=@($rows|Where-Object Mark)
  $special=switch($mode){
   'hudsave' {'HUD'}
   'huddiff' {'HUD'}
   'hudapply' {'HUD'}
   'cardiff' {'CARFFB'}
   'carapply' {'CARFFB'}
  }
  if($mode -in 'graphicsdiff','graphicsapply'){
   $special='Graphics'
   $targets=@($targets|Where-Object PC -ne 'SIMRACE-14')
   $mode=if($mode -eq 'graphicsdiff'){'settings'}else{'apply'}
  }
  if($mode -in 'mozadiff','mozaapply'){
   . "$PSScriptRoot\Moza.ps1"
   $special='MOZA'
   $mozaPacket=Get-MozaPacket (View MozaList).SelectedItems
   $targets=@($targets|Where-Object PC -ne 'SIMRACE-14')
   if(!$targets.Count){throw 'Отметьте получателей, кроме источника №14'}
   $mode=if($mode -eq 'mozadiff'){'settings'}else{'apply'}
  }
  if($mode -in 'serverdiff','serverapply'){
   $special=if((View ServerAppend).IsChecked){'ServerAdd'}else{'Server'}
   $mode=if($mode -eq 'serverdiff'){'settings'}else{'apply'}
  }
  if($mode -eq 'hudsave'){$mode='collect'}
  if($mode -in 'huddiff','cardiff'){$mode='settings'}
  if($mode -in 'hudapply','carapply'){$mode='apply'}
  $undo=$mode -eq 'undo'
  if($undo){$mode='apply'}
  if($mode -eq 'collect'){$targets=@($rows|Where-Object PC -eq (View Source).SelectedItem)}
  if($special -eq 'HUD' -and $mode -eq 'collect'){$targets=@($rows|Where-Object PC -eq 'SIMRACE-14')}
  if(!$targets.Count){throw 'Отметьте кокпиты'}
  if($mode -eq 'birdlogin13'){
   if($targets.Count -ne 1 -or $targets[0].PC -cne 'SIMRACE-13'){throw 'Отметьте только №13'}
   if($targets[0].Version -lt '2026.12.23-3'){throw 'Обновите №13 до 2026.12.23-3'}
  }
  if($mode -eq 'netbird13'){
   if($targets.Count -ne 1 -or $targets[0].PC -cne 'SIMRACE-13'){throw 'Отметьте только №13'}
   if($targets[0].Version -lt '2026.12.23-2' -or $targets[0].Uwf -ne 'Выкл'){throw 'Нужны версия 2026.12.23-2 и режим обслуживания №13'}
  }
  $choice='';$payload='';$items=@()
  $write=$mode -in 'apply','clean'
  $g=if($mode -in 'rollback','undo' -or $undo -or ($mode -in 'settings','apply' -and !$special)){(View Game).SelectedItem.Content}else{''}
  if($g -and (View Game).SelectedItem.Tag){$g=(View Game).SelectedItem.Tag}
  if($special){$g=$special}
  if($mode -eq 'clean'){
   $keys=@(ChosenKeys)
   if(!$keys.Count){throw 'Выберите категории очистки'}
   $choice=$keys -join ','
  }
  if($mode -in 'settings','apply','rollback'){$choice=$g}
  if($undo){$choice="undo$g"}
  if($mode -eq 'collect'){
   $choice=$aliases[$script:activeGame]
   if($special -eq 'HUD'){$choice='HUD'}
   if(!$choice){throw 'Выберите игры для сбора'}
   $g=$choice
  }
  if($mode -eq 'settings' -and $g -eq 'Graphics'){
   $payload=& {
    . "$PSScriptRoot\ServiceEngine.ps1"
    Get-GraphicsPacket (Find-AcInstallation).GameRoot
   }
  }
  elseif($mode -eq 'settings' -and $g -eq 'MOZA'){$payload=$mozaPacket}
  elseif($mode -eq 'settings' -and $g -notin 'CARFFB','Server','ServerAdd'){
   $dialog=[Microsoft.Win32.OpenFileDialog]::new();$dialog.Filter='Эталон SIMRACE|*.sim'
   if($g -eq 'HUD'){$dialog.Filter='HUD Assetto Corsa|AC-HUD*.sim|Эталоны|*.sim'}
   Set-PlayerDialog $dialog $playerConfig.guestUser $script:library
   if(!$dialog.ShowDialog($win)){return}
   $payload=& {
    . "$PSScriptRoot\ServiceEngine.ps1"
    $record=Read-Record $dialog.FileName
    if(!$record.Data.PSObject.Properties[$g]){throw 'Нет игры в эталоне'}
    if($g -eq 'HUD'){return $record.Data.HUD.Values}
    [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(($record.Data.$g.Values|ConvertTo-Json -Compress -Depth 8)))
   }
   if($payload.Length -gt 7200){throw 'Эталон слишком большой для одной команды'}
  }
  $eligible=@()
  foreach($row in $targets){
   $reason=''
   if(!$row.Ready -or (Get-Date) -gt $row.Last.AddSeconds(60)){$reason='Занят или нужны свежие данные'}
   elseif($g -in 'Server','ServerAdd' -and (!$row.Version -or $row.Version -lt '2026.12.21-1')){$reason='Обновите лаунчер до 2026.12.21-1'}
   elseif($g -in 'Server','ServerAdd' -and $write -and !$undo -and ($row.Game -ne $g -or $row.Mode -ne 'settings')){$reason='Повторите проверку названий'}
   elseif($g -eq 'Graphics' -and $row.Version -lt '2026.12.22-3'){$reason='Обновите лаунчер для графики'}
   elseif($g -eq 'MOZA' -and $row.Version -lt '2026.12.21-1'){$reason='Обновите лаунчер до 2026.12.21-1'}
   elseif($g -eq 'MOZA' -and $write -and $row.MozaPacket -cne $mozaPacket){$reason='Сравните выбранные профили MOZA'}
   elseif($g -in 'HUD','CARFFB' -and $row.Version -lt '2026.12.20-2'){$reason='Обновите лаунчер до 2026.12.20-2'}
   elseif($mode -in 'rollback','collect' -and $row.Version -lt '2026.12.20-1'){$reason='Обновите лаунчер до 2026.12.20-1'}
   elseif($row.WaitId){$reason='Операция ещё не завершена'}
   elseif($write -and $row.Uwf -ne 'Выкл'){$reason='Проверьте UWF'}
   elseif($write -and (!$row.Data.preview -or (Get-Date) -gt $row.Time.AddMinutes(10))){$reason=if($mode -eq 'clean'){'Повторите анализ дисков'}elseif($undo){'Проверьте последнюю копию'}elseif($g -in 'Server','ServerAdd'){'Проверьте названия'}elseif($g -eq 'CARFFB'){'Проверьте машины'}elseif($g -eq 'HUD'){'Сравните HUD'}else{'Выберите файл и сравните настройки'}}
   elseif($mode -eq 'clean' -and (!$row.Data.sizes -or !$row.Bytes)){$reason='Нет выбранных данных'}
   elseif($mode -eq 'apply' -and (($undo -and $row.Mode -ne 'rollback') -or (!$undo -and $row.Mode -ne 'settings') -or $row.Game -ne $g -or !$row.Data.changes)){$reason='Сначала сравните настройки выбранного раздела'}
   if($reason){if(!$row.WaitId){$row.Message=$reason};continue}
   $eligible+=$row
   $items+="$($row.PC)   $(if($mode -eq 'clean'){$row.Amount}elseif($mode -eq 'apply'){$row.Message})"
  }
  (View Fleet).Items.Refresh()
  if(!$eligible.Count){throw 'Нет подходящих компьютеров. Проверьте сообщения на карточках.'}
  if($mode -eq 'netbird13' -and [Windows.MessageBox]::Show($win,'Установить официальный клиент NetBird 0.84.1 на №13? Подключение к сети выполняется отдельно.','SIMRACE Control','YesNo','Question','No') -ne 'Yes'){return}
  if($write){
   $ask=if($mode -eq 'clean'){"Удалить без восстановления? "+(($keys|ForEach-Object {$labels[$_]}) -join ', ')}else{"Применить эталон $g с локальным бэкапом?"}
   if($g -eq 'MOZA'){$ask='Скопировать профили MOZA без активации? При обновлении будет сохранена резервная копия.'}
   if($g -eq 'HUD'){$ask='Применить только HUD Assetto Corsa? Бинды, звук, графика и FFB останутся на месте.'}
   if($g -eq 'CARFFB'){$ask='Сбросить индивидуальные множители машин AC до 100%? Общий FFB и бинды не изменятся.'}
   if($g -in 'Server','ServerAdd'){$ask='Переименовать серверы AC по номеру каждого ПК? Исходные настройки сохранятся в резервной копии.'}
   if($undo){$ask="Откатить $g по проверенной копии?"}
   if([Windows.MessageBox]::Show($win,"$ask`n`n$($items -join "`n")",'SIMRACE Control','YesNo','Warning','No') -ne 'Yes'){return}
   if($eligible.PC -contains 'SIMRACE-14' -and [Windows.MessageBox]::Show($win,'Включить также управляющий ПК SIMRACE-14?','SIMRACE Control','YesNo','Warning','No') -ne 'Yes'){$eligible=@($eligible|Where-Object PC -ne 'SIMRACE-14')}
   if(!$eligible.Count){return}
  }
  $public=[Security.Cryptography.X509Certificates.X509Certificate2]::new([Convert]::FromBase64String([IO.File]::ReadAllText("$PSScriptRoot\ControlPublic.txt")))
  $cert=Get-Item "Cert:\LocalMachine\My\$($public.Thumbprint)"
  $rsa=[Security.Cryptography.X509Certificates.RSACertificateExtensions]::GetRSAPrivateKey($cert)
  $lines=@{}
  try{
   foreach($row in $eligible){
    $r=@{action='maintenance';id=[guid]::NewGuid().ToString('N');target=$row.PC;until=[string][datetime]::UtcNow.AddSeconds(60).Ticks;mode=$mode;preview=$(if($write){$row.Data.preview}else{''});choice=$choice;payload=$payload}
    $r.signature=[Convert]::ToBase64String($rsa.SignData([Text.Encoding]::UTF8.GetBytes((Get-ControlText $r)),[Security.Cryptography.HashAlgorithmName]::SHA256,[Security.Cryptography.RSASignaturePadding]::Pkcs1))
    $lines[$row.PC]=$r|ConvertTo-Json -Compress
   }
  }finally{$rsa.Dispose();$cert.Dispose();$public.Dispose()}
  foreach($row in $eligible){
   $row.MozaPacket=if($g -eq 'MOZA'){$mozaPacket}else{''}
   $row.WaitId=($lines[$row.PC]|ConvertFrom-Json).id;$row.Time=Get-Date;$row.Mode=$mode;$row.Game=$g;$row.Data=$null;$row.Message='Отправка…'
   Save-ControlEvent $row.PC $mode "Запрос • $choice"
  }
  Notice "Отправлено: $($lines.Count). Пропущено: $($targets.Count-$lines.Count). Результат появится в таблице."
  Start-ClubQuery $lines
 }
 function Start-TrackBatch([bool]$check){
  if($script:trackJob){throw 'Дождитесь окончания установки'}
  $targets=@(foreach($row in $rows){
   if(!$row.Mark -or $row.PC -eq 'SIMRACE-14'){continue}
   if(!$row.Ready -or !$row.TrackIP -or $row.WaitId -or (Get-Date) -gt $row.Last.AddSeconds(60)){$row.Message='Нужен свободный ПК и свежие данные. Обновите список';continue}
   if($row.Version -lt '2026.12.22-1'){$row.Message='Обновите агент';continue}
   if(!$check -and $row.Uwf -ne 'Выкл'){$row.Message='Сначала отключите UWF';continue}
   [pscustomobject]@{pc=$row.PC;ip=$row.TrackIP}
  })
  (View Fleet).Items.Refresh()
  if(!$targets.Count){throw 'Выберите свободные ПК кроме №14'}
  if(!$check -and [Windows.MessageBox]::Show($win,"Установить Sochi Drift Challenge 2021 на $($targets.pc -join ', ')?",'Assetto Corsa','YesNo','Question','No') -ne 'Yes'){return}
  $report=[hashtable]::Synchronized(@{})
  $p=[powershell]::Create()
  [void]$p.AddScript({
   param($file,$targets,$check,$report)
   . $file
   foreach($target in $targets){
    try{
     $status=Send-Sochi $target.pc $target.ip -CheckOnly:$check
     $report[$target.pc]=if($status -eq 'installed'){'Сочи • установлена'}else{'Сочи • нет трассы'}
    }catch{$report[$target.pc]=$_.Exception.Message}
   }
  }).AddArgument("$PSScriptRoot\TrackSochi.ps1").AddArgument($targets).AddArgument($check).AddArgument($report)
  $script:trackJob=@{ps=$p;handle=$p.BeginInvoke();report=$report;targets=$targets}
  foreach($row in $rows){if($row.PC -in $targets.pc){$row.Message='Сочи • в очереди'}}
  (View Fleet).Items.Refresh()
 }
 function Update-TrackBatch{
  $batch=$script:trackJob
  if(!$batch){return}
  $done=$batch.handle.IsCompleted
  foreach($row in $rows){
   if($batch.report.ContainsKey($row.PC)){$row.Message=$batch.report[$row.PC]}
  }
  if($done){
   $script:trackJob=$null
   try{$null=$batch.ps.EndInvoke($batch.handle);Notice 'Проверяйте результат на карточках ПК.'}finally{$batch.ps.Dispose()}
   (View Fleet).Items.Refresh()
  }
 }
 (View TrackCheck).Add_Click({try{Start-TrackBatch $true}catch{Notice $_.Exception.Message}})
 (View TrackCopy).Add_Click({try{Start-TrackBatch $false}catch{Notice $_.Exception.Message}})
 $win.Add_Closing({param($sender,$eventArgs)if($script:trackJob){$eventArgs.Cancel=$true;Notice 'Дождитесь передачи трассы.'}})
 function Show-Details{
  $row=(View Fleet).SelectedItem
  if(!$row){throw 'Нажмите на карточку ПК'}
  $text=@($row.Message)+@($row.Volumes|ForEach-Object {$_.Label})
  if($row.Data.sizes){
   foreach($k in $labels.Keys){$text+="$($labels[$k])     $(SizeText $row.Data.sizes.$k)"}
   $text+='';$text+='Steam • игры по разделам'
   foreach($game in $row.Data.games){$text+="$($game.drive)  $($game.name)     $(SizeText $game.bytes)"}
  }
  $text+=@($row.Data.changes)
  if($row.Game -in 'Server','ServerAdd'){
   $dialog=[Windows.Window]::new();$dialog.Owner=$win;$dialog.Title="$($row.PC) • Серверы AC"
   $dialog.Width=[Math]::Min(920,$win.ActualWidth);$dialog.Height=[Math]::Min(600,$win.ActualHeight)
   $dialog.WindowStartupLocation='CenterOwner'
   $list=[Windows.Controls.TextBox]::new();$list.IsReadOnly=$true;$list.VerticalScrollBarVisibility='Auto'
   $list.TextWrapping='Wrap';$list.Background='#191B20';$list.Foreground='White';$list.Padding=16;$list.FontSize=15
   $list.Text=$text -join "`r`n`r`n";$dialog.Content=$list;[void]$dialog.ShowDialog()
  }else{[void][Windows.MessageBox]::Show($win,($text -join "`n"),$row.PC)}
 }
 (View All).Add_Click({foreach($r in $rows){$r.Mark=$r.Ready};Recount})
 (View None).Add_Click({foreach($r in $rows){$r.Mark=$false};Recount})
 (View Refresh).Add_Click({try{Start-ClubQuery @{}}catch{Notice $_.Exception.Message}})
 (View Details).Add_Click({try{Show-Details}catch{Notice $_.Exception.Message}})
 foreach($btn in 'Scan','Clean','Settings','Apply','Collect','Rollback','Undo','NetBird13','BirdLogin13','GraphicsDiff','GraphicsApply','MozaDiff','MozaApply','HudSave','HudDiff','HudApply','CarDiff','CarApply','ServerDiff','ServerApply'){(View $btn).Add_Click({try{Send-Work $this.Name.ToLowerInvariant()}catch{Notice $_.Exception.Message}})}
 $timer=[Windows.Threading.DispatcherTimer]::new();$timer.Interval=[TimeSpan]::FromMilliseconds(400)
 $timer.Add_Tick({
  try{
   Finish-ClubQuery
   Update-TrackBatch
   $flags=($rows.Mark -join ',')+'|'+(@(ChosenKeys) -join ',')
   if($flags -ne $script:flags){$script:flags=$flags;Recount}
   if(!$script:job -and (Get-Date) -ge $script:next){Start-ClubQuery @{}}
  }catch{Notice $_.Exception.Message}
 })
 $win.Add_Closed({$timer.Stop();if($script:job){$script:job.ps.Stop();$script:job.ps.Dispose()}})
 Notice 'Для просмотра сведений нажмите на карточку и выберите «Подробности».'
 if($Check){Recount;$win.Content.Measure([Windows.Size]::new(1150,810));return}
 $timer.Start();[void]$win.ShowDialog()
}catch{if($Check){throw};[void][Windows.MessageBox]::Show($_.Exception.Message,'SIMRACE Control')}
