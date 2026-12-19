$script:cleanMessage=""
if(!('CleanSet' -as [type])){Add-Type -Path "$PSScriptRoot/CleanSet.cs"}
$script:cleanTask=$null
$script:deleting=$false
$script:cleanItems=@()
$cleanTimer=[Windows.Threading.DispatcherTimer]::new()
$cleanTimer.Interval=[TimeSpan]::FromMilliseconds(200)
function New-CleanList {
 $local=[Environment]::GetFolderPath('LocalApplicationData')
 $steam="${env:ProgramFiles(x86)}\Steam\steamapps"
 [CleanSet]::new('Кэш • NVIDIA',"$local\NVIDIA\DXCache",'cache')
 [CleanSet]::new('Кэш • DirectX',"$local\D3DSCache",'cache')
 [CleanSet]::new('Кэш • ETS2',"$docs\Euro Truck Simulator 2\cache",'cache')
 [CleanSet]::new('Кэш • шейдеры Steam',"$steam\shadercache",'cache')
 [CleanSet]::new('Временные • пользователь',"$local\Temp",'temp')
 [CleanSet]::new('Временные • Windows',"$env:windir\Temp",'temp')
 [CleanSet]::new("Корзина • $env:SystemDrive • текущий пользователь","$env:SystemDrive\",'bin')
 [CleanSet]::new('Реплеи • Assetto Corsa',"$docs\Assetto Corsa\replay",'.acreplay')
 [CleanSet]::new('Реплеи • Assetto Corsa • файл cr',"$docs\Assetto Corsa\replay",'cr')
 [CleanSet]::new('Реплеи • ACC',"$docs\Assetto Corsa Competizione\Replay",'.rpy')
 [CleanSet]::new('Реплеи • iRacing',"$docs\iRacing\replay",'.rpy')
 [CleanSet]::new('Реплеи • Le Mans Ultimate',"$steam\common\Le Mans Ultimate\UserData\Replays",'.vcr')
}
function Format-CleanSize([long]$n){
 if($n -ge 1GB){return ('{0:N2} ГБ' -f ($n/1GB))}
 if($n -gt 0 -and $n -lt 1MB){return '< 1 МБ'}
 '{0:N1} МБ' -f ($n/1MB)
}
function Get-CleanSelection {
 foreach($box in (Ui CleanRows).Children){if($box.IsChecked){$box.Tag}}
}
function Update-Estimate {
 $total=0L;$count=0L
 foreach($item in Get-CleanSelection){$total+=$item.Bytes;$count+=$item.Count}
 (Ui Estimate).Text="$(Format-CleanSize $total)   ·   $count шт."
 (Ui Purge).IsEnabled=($count -gt 0 -and !$script:cleanTask)
}
function Invoke-CleanWork([CleanSet[]]$items,[bool]$remove){
 $script:deleting=$remove
 $script:cleanTask=[CleanSet]::Run($items,$remove)
 foreach($key in 'CleanRows','Rescan','Unmark','Purge'){(Ui $key).IsEnabled=$false}
 $cleanTimer.Start()
}
function Start-CleanScan([string]$message=''){
 if($script:cleanTask){return}
 (Ui CleanRows).Children.Clear()
 Update-Estimate
 $script:cleanItems=@(New-CleanList)
 (Ui CleanResult).Text="$message  Подсчёт…"
 $script:cleanMessage=$message
 Invoke-CleanWork $script:cleanItems $false
}
function Complete-CleanWork {
 if(!$script:cleanTask -or !$script:cleanTask.IsCompleted){return}
 $cleanTimer.Stop()
 $task=$script:cleanTask;$script:cleanTask=$null
 foreach($key in 'CleanRows','Rescan','Unmark'){(Ui $key).IsEnabled=$true}
 $result=$task.GetAwaiter().GetResult()
 if($script:deleting){
  $script:deleting=$false
  Start-CleanScan "Удалено $($result[0]) шт. • $(Format-CleanSize $result[1]) • пропущено $($result[2])."
  return
 }
 $miss=0
 foreach($item in $script:cleanItems){
  $miss+=$item.Skipped
  if(!$item.Count){continue}
  $box=[Windows.Controls.CheckBox]::new()
  $box.Tag=$item;$box.ToolTip=$item.Root;$box.Margin='4,6,6,6'
  $box.HorizontalContentAlignment='Stretch'
  $panel=[Windows.Controls.DockPanel]::new()
  $size=[Windows.Controls.TextBlock]::new();$size.Text=Format-CleanSize $item.Bytes
  $size.Foreground='#FDAB01';$size.FontWeight='SemiBold'
  [Windows.Controls.DockPanel]::SetDock($size,'Right')
  [void]$panel.Children.Add($size)
  $label=[Windows.Controls.TextBlock]::new();$label.Text="$($item.Title)   ·   $($item.Count) шт."
  [void]$panel.Children.Add($label);$box.Content=$panel
  $box.Add_Checked({Update-Estimate});$box.Add_Unchecked({Update-Estimate})
  [void](Ui CleanRows).Children.Add($box)
 }
 (Ui CleanResult).Text=$script:cleanMessage
 if($miss){(Ui CleanResult).Text+=" Пропущено при подсчёте: $miss."}
 if(!(Ui CleanRows).Children.Count){(Ui CleanResult).Text+=' Нет доступных файлов.'}
 Update-Estimate
}
$cleanTimer.Add_Tick({Run-Ui {Complete-CleanWork}})
(Ui Rescan).Add_Click({Run-Ui {Start-CleanScan}})
(Ui Unmark).Add_Click({foreach($box in (Ui CleanRows).Children){$box.IsChecked=$false}})
(Ui Purge).Add_Click({Run-Ui {
 $chosen=@(Get-CleanSelection)
 if(!$chosen.Count -or $script:cleanTask){return}
 $summary=($chosen|ForEach-Object {"$($_.Title)  •  $(Format-CleanSize $_.Bytes)"}) -join "`n"
 if(!(Confirm "Удалить без возможности восстановления?`n`n$summary`n`nИтого примерно $((Ui Estimate).Text)")){return}
 Assert-Quiet @('AC','ACC','IR','ETS') $true
 if(Get-Process -Name 'Le Mans Ultimate','LeMansUltimate' -ErrorAction SilentlyContinue){throw 'Закройте LMU.'}
 (Ui CleanResult).Text='Очистка…'
 Invoke-CleanWork $chosen $true
}})
$w.Add_Closing({param($sender,$eventArgs)
 if($script:cleanTask -and $script:deleting){$eventArgs.Cancel=$true;Report 'Дождитесь завершения очистки.'}
})
$w.Add_Closed({$cleanTimer.Stop()})

