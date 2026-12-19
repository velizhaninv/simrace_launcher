#requires -Version 5.1
param([switch]$SmokeTest,$Owner,[string]$Library)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework, System.Windows.Forms
. "$PSScriptRoot/ServiceEngine.ps1"
$w=[Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText("$PSScriptRoot/LocalService.xaml"))
if($Owner){$w.Owner=$Owner}
if(!$Library){$Library=Join-Path $env:LOCALAPPDATA 'SIMRACE\Control\Presets'}
$pack=Join-Path $Library 'Эталон.sim'
$w.Title='SIMRACE Control   /   Только на SIMRACE-14'
function Ui($name){$control=$w.FindName($name); if(!$control){throw "Нет элемента $name"};$control}
(Ui Logo).Source=[Windows.Media.Imaging.BitmapImage]::new([uri](Join-Path $PSScriptRoot 'logo.png'))
(Ui Pc).Text=$env:COMPUTERNAME
(Ui User).Text=$env:USERNAME
(Ui VaultPath).Text=$vault
(Ui ServerTitle).Text="Серверы AC   /   $env:COMPUTERNAME"
$notes=@{
 AC='Эффекты и усиление руля, качество изображения, громкость и штатный HUD. CSP, CMRT и фильтры не устанавливаются.'
 ACC='Эффекты только для одной MOZA R9 Base. Звук, HUD и качество графики без замены аудиоустройства, разрешения и профилей машин.'
 ETS='Графика, громкость, HUD и константы FFB. Профиль выбирается на главной. Графика общая для всех профилей.'
 IR='Частичный перенос для монитора. Сглаживание и демпфирование, общая громкость, дельта, индикаторы и детализация графики.'
}
$pages=[ordered]@{HomeBtn='Overview';GamesBtn='GamePage';BackupBtn='History';CleanBtn='CleanPage';DiskBtn='DiskPage'}
$titles=@{HomeBtn='Перенос настроек';GamesBtn='Игры';BackupBtn='Резервные копии';CleanBtn='Очистка';DiskBtn='Диски и игры'}
$checks=@{};$labels=@{};$tabs=@{}
$active='AC';$customDir=''
function Report($msg){(Ui Status).Text=$msg}
function Confirm($msg){
 [Windows.MessageBox]::Show($w,$msg,'SIMRACE','YesNo','Question','No') -eq 'Yes'
}
function Run-Ui([scriptblock]$action){
 try{$w.Cursor='Wait';& $action}
 catch{Report 'Операция прервана. Проверьте сообщение об ошибке.';[void][Windows.MessageBox]::Show($w,$_.Exception.Message,'SIMRACE','OK','Warning')}
 finally{$w.Cursor=$null}
}
function Show-Game($key){
 $script:active=$key
 (Ui GameTitle).Text=$games[$key]
 (Ui Details).Text=$notes[$key]
 (Ui Servers).Visibility=if($key -eq 'AC'){'Visible'}else{'Collapsed'}
 foreach($t in $tabs.Keys){$tabs[$t].Foreground=if($t -eq $key){'#FDAB01'}else{'White'}}
}
. "$PSScriptRoot/Disks.ps1"
. "$PSScriptRoot/Cleanup.ps1"
function Show-Page($key){if($key -eq 'CleanBtn' -and !$script:cleanTask -and !(Ui CleanRows).Children.Count){Start-CleanScan}if($key -eq 'DiskBtn'){Show-Space}
 foreach($tab in $pages.Keys){
  (Ui $pages[$tab]).Visibility=if($tab -eq $key){'Visible'}else{'Collapsed'}
  (Ui $tab).Foreground=if($tab -eq $key){'#FDAB01'}else{'White'}
 }
 (Ui Heading).Text=$titles[$key]
 if($key -eq 'BackupBtn'){
  $list=Ui Copies
  $list.Items.Clear()
  if([IO.Directory]::Exists($vault)){
   foreach($folder in Get-ChildItem -LiteralPath $vault -Directory | Sort-Object Name -Descending){
    if([IO.File]::Exists("$($folder.FullName)/index.sim")){
     $parts=$folder.Name.Split('_')
     $title=$folder.CreationTime.ToString('dd.MM.yyyy   HH:mm:ss')+'     /     '+$parts[1].Replace('Server','Серверы AC')
     [void]$list.Items.Add([pscustomobject]@{Title=$title;Path=$folder.FullName})
    }
   }
  }
  if($list.Items.Count){$list.SelectedIndex=0;Report "Копий на этом ПК • $($list.Items.Count)"}else{Report 'На этом ПК пока нет резервных копий.'}
 }
}
function Refresh-Local([bool]$auto){
 $state='UWF не обнаружен'
 if(Test-Path "$env:windir/System32/uwfmgr.exe"){
  $state='UWF • не удалось прочитать состояние'
  try{
   $filter=Get-CimInstance -Namespace 'root\standardcimv2\embedded' -ClassName UWF_Filter -OperationTimeoutSec 5
   if($null -ne $filter.CurrentEnabled){
    $state=if($filter.CurrentEnabled){'UWF включён • запись заблокирована'}else{'UWF выключен'}
    if($filter.CurrentEnabled -ne $filter.NextEnabled){$state+=' • переключение после перезагрузки'}
   }
  }catch{}
 }
 (Ui Health).Text=$state
 $ref=$null
 if([IO.File]::Exists($pack)){$ref=Read-Record $pack}
 foreach($key in $games.Keys){
  $ready=$true
  try{
   $found=@(Resolve-Game $key)
   $info="Файлов • $($found.Count)"
   if($key -eq 'ETS' -and $found.Id -notcontains 'eth'){$info+='   /   без HUD'}
   $checks[$key].ToolTip=($found | ForEach-Object {"$($_.Doc.Path) • $($_.Fields.Values.Count)"}) -join "`n"
  }catch{$ready=$false;$info=if($key -eq 'ETS' -and !$script:etsPath){'Выберите профиль ниже'}else{'Проверьте файлы • наведите курсор'};$checks[$key].ToolTip=$_.Exception.Message}
  $has=$ref -and $ref.Data.PSObject.Properties[$key]
  if($has){$info+="    •    эталон $($ref.Data.$key.PC)   $($ref.Data.$key.Date)"}else{$info+='    •    нет эталона'}
  $labels[$key].Text=$info
$checks[$key].IsEnabled=$ready;if(!$ready){$checks[$key].IsChecked=$false};if($auto){$checks[$key].IsChecked=$ready -and (!$ref -or $has)}
 }
 (Ui Hint).Text=if($ref){"Эталон хранится в Control. При сборе обновятся только отмеченные игры.`n$pack"}else{'На настроенном ПК нажмите «Собрать эталон». Затем выберите его в разделе «Эталоны» Control.'}
}
function Selected-Games{
 $result=@($games.Keys | Where-Object {$checks[$_].IsChecked})
 if(!$result.Count){throw 'Отметьте хотя бы одну игру.'}
 $result
}
function Present-Plan([object[]]$changes,[bool]$preview=$false){
 if(!$changes.Count){Report 'Изменений нет. Файлы остались на месте.';return}
 $summary=($changes.Label -join "`n")
 if($changes.Count -gt 15 -or $summary.Length -gt 1100){
  $viewer=[Windows.Window]::new()
  $viewer.Owner=$w;$viewer.Title='Проверка изменений';$viewer.Width=720;$viewer.Height=480;$viewer.WindowStartupLocation='CenterOwner'
  $box=[Windows.Controls.TextBox]::new();$box.IsReadOnly=$true;$box.TextWrapping='Wrap';$box.VerticalScrollBarVisibility='Auto';$box.Text=$summary;$box.FontSize=16
  $viewer.Content=$box;[void]$viewer.ShowDialog()
  $summary="Файлов в списке • $($changes.Count)"
 }elseif($preview){[void][Windows.MessageBox]::Show($w,$summary,'Отличия от эталона')}
 if($preview){Report "Отличаются файлы • $($changes.Count). Записи не было.";return}
 if(!(Confirm "$summary`n`nСоздать локальную копию и применить изменения?")){Report 'Отменено до записи.';return}
 Commit-Changes $changes
 Report "Готово. Записано и проверено файлов • $($changes.Count). Копия доступна в разделе «Откат»."
}
function Transfer($mode,[string[]]$selection){
 if($selection -contains 'ETS'){
  $ids=@((Resolve-Game ETS).Id)
  $details="ETS2 • $((Ui EtsProfile).SelectedItem.Title)`nГрафика общая для всех профилей."
  if($ids -notcontains 'eth' -or ($mode -ne 'Export' -and !((Read-Record $pack).Data.PSObject.Properties['ETS'] -and (Read-Record $pack).Data.ETS.Values.PSObject.Properties['eth']))){
   $details+="`nHUD пропускается. Нет локального config.cfg профиля или данных HUD в эталоне."
  }
  if(!(Confirm "$details`nПродолжить?")){return}
 }
 if($mode -eq 'Export'){
  if([IO.File]::Exists($pack) -and !(Confirm "Обновить эталон с ПК $env:COMPUTERNAME для игр $($selection -join ', ')?")){return}
  [void][IO.Directory]::CreateDirectory($Library)
  Export-Games $selection
  Refresh-Local $false
  Report "Эталон сохранён • $($selection -join ', '). Файл доступен в папке эталонов Control."
 }else{Present-Plan @(Plan-Games $selection) ($mode -eq 'Compare')}
}
foreach($key in $games.Keys){
 $cb=[Windows.Controls.CheckBox]::new()
 $cb.Margin=[Windows.Thickness]::new(14,10,14,10);$cb.ToolTip=$notes[$key]
 $stack=[Windows.Controls.StackPanel]::new()
 $name=[Windows.Controls.TextBlock]::new();$name.Text=$games[$key];$name.FontWeight='SemiBold';$name.FontSize=16
 $label=[Windows.Controls.TextBlock]::new();$label.Foreground='#B9BCC3';$label.FontSize=13
 [void]$stack.Children.Add($name);[void]$stack.Children.Add($label);$cb.Content=$stack
 $row=[Windows.Controls.Border]::new();$row.Background='#212327';$row.CornerRadius=[Windows.CornerRadius]::new(6);$row.Margin=[Windows.Thickness]::new(0,0,0,5);$row.Child=$cb
 [void](Ui Rows).Children.Add($row)
 $checks[$key]=$cb;$labels[$key]=$label
 $button=[Windows.Controls.Button]::new();$button.Content=$key;$button.Tag=$key
 $button.Add_Click({Show-Game $this.Tag})
 [void](Ui Tabs).Children.Add($button);$tabs[$key]=$button
}
foreach($key in $pages.Keys){(Ui $key).Add_Click({$dest=$this.Name;Run-Ui {Show-Page $dest}})}
(Ui Clear).Add_Click({foreach($cb in $checks.Values){$cb.IsChecked=$false}})
(Ui SelectAll).Add_Click({foreach($cb in $checks.Values){$cb.IsChecked=$cb.IsEnabled}})
function Load-Profiles {
 $box=Ui EtsProfile
 $old=$script:etsPath
 $script:loading=$true
 try{
  $box.Items.Clear()
  $script:etsPath=''
  foreach($p in Get-EtsProfiles){
   [void]$box.Items.Add($p)
   if($p.FullName -eq $old){$box.SelectedItem=$p}
  }
  if($box.Items.Count -eq 1 -and !$old){$box.SelectedIndex=0}
  if($box.SelectedItem){$script:etsPath=$box.SelectedItem.FullName}
 }finally{$script:loading=$false}
}
(Ui EtsProfile).Add_SelectionChanged({
 if(!$script:loading){
  $script:etsPath=(Ui EtsProfile).SelectedItem.FullName
  Run-Ui {Refresh-Local $false;$checks.ETS.IsChecked=$checks.ETS.IsEnabled}
 }
})
(Ui Refresh).Add_Click({Run-Ui {Load-Profiles;Refresh-Local $true;Report 'Список обновлён.'}})
(Ui Apply).Add_Click({Run-Ui {Transfer Apply @(Selected-Games)}})
(Ui Collect).Add_Click({Run-Ui {Transfer Export @(Selected-Games)}})
(Ui Compare).Add_Click({Run-Ui {Transfer Compare @(Selected-Games)}})
(Ui GameApply).Add_Click({Run-Ui {Transfer Apply @($active)}})
(Ui GameExport).Add_Click({Run-Ui {Transfer Export @($active)}})
(Ui GameCheck).Add_Click({Run-Ui {Transfer Compare @($active)}})
(Ui Browse).Add_Click({Run-Ui {
 $browse=[Windows.Forms.FolderBrowserDialog]::new()
 $browse.Description='Выберите родительскую папку пресетов SERVER_00, SERVER_01 и т. д.'
 $browse.ShowNewFolderButton=$false
 if($browse.ShowDialog() -eq 'OK'){$script:customDir=$browse.SelectedPath;(Ui ServerPath).Text=$customDir}
 $browse.Dispose()
}})
(Ui Rename).Add_Click({Run-Ui {
 $dir=$customDir
 if(!$dir){$ac=Find-AcInstallation;Assert-AcCmClosed $ac.CmPath;$dir=$ac.PresetsRoot}
 if(!$dir){throw 'Не удалось найти пресеты. Нажмите «Папка пресетов…».'}
 (Ui ServerPath).Text=$dir
 Present-Plan @(Plan-Servers $dir)
}})
(Ui Restore).Add_Click({Run-Ui {
 $item=(Ui Copies).SelectedItem
 if(!$item){throw 'Выберите резервную копию.'}
 Present-Plan @(Plan-Restore $item.Path)
 Show-Page BackupBtn
}})
(Ui OpenFolder).Add_Click({Run-Ui {[void][IO.Directory]::CreateDirectory($vault);Invoke-Item -LiteralPath $vault}})
Show-Game AC
Show-Page HomeBtn

if($SmokeTest){Load-Profiles;Refresh-Local $true;$w.UpdateLayout();return}else{Run-Ui {Load-Profiles;Refresh-Local $true}}
[void]$w.ShowDialog()
