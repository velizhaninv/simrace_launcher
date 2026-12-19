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
function Select-Section($section){
 $sets=@{OverviewTab='';PresetsTab='Capture Transfer Settings Apply';DiskTab='Storage';CleanTab='Storage Choices Clean';UndoTab='Transfer Rollback Undo'}
 $help=@{OverviewTab='Отметьте кокпиты и выберите раздел слева. Для изменений требуется свободный сеанс и отключённый UWF.';PresetsTab='Выберите источник и игры для сбора. Для применения отметьте получателей в таблице и сравните настройки выбранной игры.';DiskTab='Выполните анализ и откройте «Подробности» нужной строки.';CleanTab='Выполните анализ, выберите категории и проверьте объём. Удаление необратимо.';UndoTab='Проверяется последняя отдельная копия выбранной игры. Для более ранних копий откройте локальный Service.'}
 foreach($n in 'Capture','Transfer','Settings','Apply','Storage','Clean','Choices','Rollback','Undo'){
  (View $n).Visibility=if($n -in $sets[$section].Split(' ')){'Visible'}else{'Collapsed'}
 }
 foreach($n in $sets.Keys){(View $n).Foreground=if($section -eq $n){'#FFBA4A'}else{'White'}}
 (View Help).Text=$help[$section]
}
foreach($button in (View Menu).Children){
 if($button -is [Windows.Controls.Button]){$button.Margin='0,0,0,7'}
}
foreach($n in 'OverviewTab','PresetsTab','DiskTab','CleanTab','UndoTab'){(View $n).Add_Click({Select-Section $this.Name})}
foreach($n in 'AC','ACC','IR','ETS'){
 $b=[Windows.Controls.CheckBox]::new();$b.Content=$n;$b.Margin='6,4';$b.Foreground='White'
 [void](View PickGames).Children.Add($b)
}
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
(View LocalTab).Add_Click({try{& "$PSScriptRoot\LocalService.ps1" -Owner $win -Library $script:library}catch{Notice $_.Exception.Message}})
Select-Section OverviewTab

