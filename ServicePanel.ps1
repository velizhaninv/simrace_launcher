$script:library=Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'SIMRACE\Control\Presets'
$script:journal=Join-Path (Split-Path $script:library) 'Control.log'
function Save-ControlEvent($pc,$mode,$message){
 try{
  [void][IO.Directory]::CreateDirectory((Split-Path $script:journal))
  $clean=([string]$message -replace '[\r\n]+',' ')
  Add-Content -LiteralPath $script:journal -Encoding UTF8 -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')   $pc   $mode   $clean"
 }catch{Notice 'Не удалось сохранить журнал'}
}
function Save-ControlBundle($source,$result,$selection){
 if($source -notin $rows.PC -or !$result.bundle -or $result.bundle.Length -gt 22000){throw 'Неверный ответ источника'}
 if($selection -ceq 'HUD'){
  if($source -cne 'SIMRACE-14' -or $result.bundle.Length -gt 7200){throw 'Недопустимый источник HUD'}
  . "$PSScriptRoot\ServiceEngine.ps1"
  $null=Get-HudCodec layout
  $info=[ClubHud]::Unpack($result.bundle)|ConvertFrom-Json
  if($info.version -ne 1 -or !$info.items.layout){throw 'Повреждён пакет HUD'}
  [void][IO.Directory]::CreateDirectory($script:library)
  Assert-AcPlainPath $script:library
  $dst=Join-Path $script:library ("AC-HUD_SIMRACE-14_$(Get-Date -Format yyyyMMdd-HHmmssfff).sim")
  Save-Record $dst @{Version=1;Data=@{HUD=@{PC=$source;Date=(Get-Date -Format 'dd.MM.yy HH:mm');Values=$result.bundle}}}
  return $dst
 }
 $data=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($result.bundle))|ConvertFrom-Json
 . "$PSScriptRoot\ServiceEngine.ps1"
 $out=@{}
 foreach($prop in $data.PSObject.Properties){
  $g=$prop.Name
  if($g -cnotin $selection.Split(',') -or !$games.Contains($g)){throw 'Запрошены другие игры'}
  $values=$prop.Value
  foreach($id in $files[$g].Keys){
   if($id -eq 'eth' -and !$values.PSObject.Properties[$id]){continue}
   if(!$values.PSObject.Properties[$id]){throw 'Неполный набор параметров'}
   foreach($field in $values.$id.PSObject.Properties){
    if($field.Value -isnot [string] -or $field.Value.Length -gt 40 -or $field.Value -notmatch '^(true|false|-?[0-9]+(\.[0-9]+)?([Ee][+-]?[0-9]+)?)$'){throw "Недопустимый параметр $id"}
   }
  }
  $out[$g]=@{PC=$source;Date=(Get-Date -Format 'dd.MM.yy HH:mm');Values=$values}
 }
 if(!$out.Count){throw 'Пустой эталон'}
 [void][IO.Directory]::CreateDirectory($script:library)
 Assert-AcPlainPath $script:library
 $dst=Join-Path $script:library ("$(Get-Date -Format yyyyMMdd-HHmmssfff)_"+$source+'_'+(($out.Keys|Sort-Object) -join '-')+'.sim')
 Save-Record $dst @{Version=1;Data=$out}
 $dst
}
$script:catalog=[ordered]@{}
$script:gameButtons=@{}
$script:activeGame=''
$aliases=@{'assetto-corsa'='AC';acc='ACC';ets2='ETS';'assetto-corsa-evo'='AC EVO';'le-mans-ultimate'='LMU';'city-car-driving-2'='City Car Driving 2';ams2='AMS2'}
$apps=(Get-Content "$PSScriptRoot\apps.json" -Raw -Encoding UTF8|ConvertFrom-Json).apps
foreach($app in $apps|Where-Object {$_.id -ne 'iracing'}|Sort-Object @{Expression={switch($_.id){'assetto-corsa'{0};'acc'{1};'ets2'{2};default{3}}}},name){
 $id=$app.id
 $label=if($aliases[$id]){$aliases[$id]}else{$app.name}
 $script:catalog[$id]=$app
 $b=[Windows.Controls.Button]::new();$b.Content=$label;$b.Tag=$id;$b.ToolTip=$app.name
 $b.Add_Click({Select-Section $this.Tag})
 $script:gameButtons[$id]=$b
 [void](View GamesMenu).Children.Add($b)
}
function Update-GameCards{
 foreach($row in $rows){
  $row.GameInfo=''
  if($script:activeGame){
   $app=$script:catalog[$script:activeGame]
   $found=@($row.Inventory|Where-Object {$_.appId -and $_.appId -eq $app.steamAppId})
   if($found.Count){$row.GameInfo=($found|ForEach-Object {"$($_.drive)  $(SizeText $_.bytes)"}) -join ' · '}
   elseif($row.HasScan){$row.GameInfo='Нет в найденных библиотеках Steam'}
  }
 }
}
function Update-MozaList {
 try{
  . "$PSScriptRoot\Moza.ps1"
  (View MozaList).ItemsSource=@(Get-MozaCatalog (Get-MozaSource)|Sort-Object Title)
  Notice "Профилей №14: $((View MozaList).Items.Count). Обновление сохраняет прежний файл в MOZA Pit House\SIMRACE-Backups."
 }catch{(View MozaList).ItemsSource=$null;Notice "Профили №14 недоступны. $_"}
}
(View MozaRefresh).Add_Click({Update-MozaList})
function Select-Section($section){
 $visible=@()
 $title='Кокпиты'
 $help='Отметьте ПК на карточках. Полосы показывают занятое место. Для записи завершите сеанс и отключите UWF.'
 if($section -eq 'ProfileMode'){$section='assetto-corsa'}
 $script:activeGame=if($section -in 'GraphicsTab','HudTab','TrackTab','ServerTab','CarTab'){'assetto-corsa'}elseif($script:catalog.Contains($section)){$section}else{''}
 $code=$aliases[$script:activeGame]
 if($script:activeGame){
  $title=$script:gameButtons[$script:activeGame].Content
  if($code -eq 'AC'){$visible+='AcModes'}
  if($section -eq 'GraphicsTab'){
   $visible+='GraphicsTools';$help='Видео и 6 профилей CSP с №14. Моды и ReShade должны совпадать. Разрешение, частота и управление сохраняются.'
  }elseif($section -eq 'HudTab'){
   $visible+='HudTools';$help='Сохраните HUD с №14 или используйте готовый файл. Отметьте получателей и сравните расположение виджетов.'
  }elseif($section -eq 'TrackTab'){
   $visible+='TrackTools'
   $help='Отметьте свободные ПК. Установка доступна при выключенном UWF. Существующие копии останутся без изменений. Дождитесь сообщения на карточке перед возвратом защиты.'
  }elseif($section -eq 'ServerTab'){
   $visible+='ServerTools'
   $help='Отметьте ПК. В конце названий номер 1–14 заменится номером каждого ПК. Пример для №7 — GERMAN 13 → GERMAN 7. Перед записью проверьте список в «Подробностях».'
  }elseif($section -eq 'CarTab'){
   $visible+='CarTools';$help='Выберите ПК. Сброс вернёт множители всех машин к 100%. Общий FFB и бинды сохранятся.'
  }elseif($code -in 'AC','ACC','ETS'){
   $visible+=@('Capture','Transfer','Settings','Apply')
   (View Game).SelectedIndex=@('AC','ACC','ETS').IndexOf($code)
   $help='Сверху выберите источник эталона. Для переноса отметьте получателей на карточках и сравните файл. Сравнение действует 10 минут.'
   if($code -eq 'AC'){$help+=' В эталон входит общий FFB. Множители машин сбрасываются отдельно.'}
  }else{
   $visible+='Storage';$help='Отметьте свободные ПК и запустите анализ. На карточках появятся раздел и размер игры в Steam. Перенос настроек для этой игры недоступен.'
  }
 }elseif($section -eq 'ProgramsTab'){
  $title='Программы';$visible+='ProgramTools'
  $help='Тест на №13. Отметьте свободный №13 в режиме обслуживания. После установки войдите в NetBird на этом ПК.'
 }elseif($section -eq 'MozaTab'){
  $title='MOZA Pit House';$visible+='MozaTools'
  $help='Выберите до трёх профилей №14 и отметьте ПК с тем же оборудованием. Сравните и скопируйте. После перезапуска Pit House выберите профиль вручную.'
  if(!(View MozaList).Items.Count){Update-MozaList}
 }elseif($section -eq 'DiskTab'){
  $title='Диски и очистка';$visible=@('Storage','Choices','Clean')
  $help='Отметьте ПК и запустите анализ библиотек Steam и файлов для очистки. Выберите категории и проверьте объём перед удалением. Восстановление удалённых файлов недоступно.'
 }elseif($section -eq 'UndoTab'){
  $title='Восстановление';$visible=@('Transfer','Game','Rollback','Undo')
  $help='Выберите ПК и игру или раздел AC. На каждом ПК восстановятся его настройки из последней копии перед применением. Сначала проверьте список изменений.'
  (View Game).SelectedIndex=0
 }
 foreach($n in 'ProgramTools','MozaTools','Capture','Transfer','Game','Settings','Apply','AcModes','GraphicsTools','HudTools','TrackTools','ServerTools','CarTools','Storage','Clean','Choices','Rollback','Undo'){
  (View $n).Visibility=if($visible -contains $n){'Visible'}else{'Collapsed'}
 }
 foreach($n in 'OverviewTab','ProgramsTab','MozaTab','DiskTab','UndoTab','GraphicsTab','HudTab','TrackTab','ServerTab','CarTab','ProfileMode'){
  (View $n).Foreground=if($n -eq $section -or ($n -eq 'ProfileMode' -and $section -eq 'assetto-corsa')){'#FFBA4A'}else{'White'}
 }
 foreach($id in $script:gameButtons.Keys){$script:gameButtons[$id].Foreground=if($id -eq $script:activeGame){'#FFBA4A'}else{'White'}}
 (View PageTitle).Text=$title
 (View Help).Text=$help
 Update-GameCards
 if(Get-Command Recount -CommandType Function -ErrorAction Ignore){Recount}else{(View Fleet).Items.Refresh()}
}
foreach($button in @((View Menu).Children)+@((View GamesMenu).Children)){
 if($button -is [Windows.Controls.Button]){$button.Margin='0,0,0,3';$button.Padding='12,6'}
}
foreach($n in 'OverviewTab','ProgramsTab','MozaTab','DiskTab','UndoTab','ProfileMode','GraphicsTab','HudTab','TrackTab','ServerTab','CarTab'){(View $n).Add_Click({Select-Section $this.Name})}
(View Source).ItemsSource=$rows.PC
(View Source).SelectedItem='SIMRACE-14'
(View Library).Add_Click({try{[void][IO.Directory]::CreateDirectory($script:library);Invoke-Item -LiteralPath $script:library}catch{Notice $_.Exception.Message}})
(View LogTab).Add_Click({
 if(!(Test-Path -LiteralPath $script:journal)){Notice 'В журнале пока нет записей';return}
 $viewer=[Windows.Window]::new();$viewer.Owner=$win;$viewer.Width=860;$viewer.Height=540;$viewer.Title='Журнал Control';$viewer.WindowStartupLocation='CenterOwner'
 $t=[Windows.Controls.TextBox]::new();$t.IsReadOnly=$true;$t.VerticalScrollBarVisibility='Auto';$t.TextWrapping='Wrap';$t.Background='#191B20';$t.Foreground='White';$t.Padding=14;$t.FontSize=14
 $t.Text=(Get-Content -LiteralPath $script:journal -Tail 300 -Encoding UTF8) -join "`r`n"
 $viewer.Content=$t;[void]$viewer.ShowDialog()
})
(View WindowsTab).Add_Click({try{Start-Process 'http://127.0.0.1:8014/system'}catch{Notice $_.Exception.Message}})

Select-Section OverviewTab
