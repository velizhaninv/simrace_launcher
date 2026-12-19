$script:worker=$null
function Show-Space {
 $aliases=@(subst.exe | ForEach-Object {if($_ -match '^([A-Z]:)' ){$Matches[1]}})
 $drives=foreach($d in [IO.DriveInfo]::GetDrives()){
  if($d.Name.Substring(0,2) -notin $aliases -and $d.DriveType -eq 'Fixed' -and $d.IsReady -and !(Get-PSDrive -Name $d.Name[0] -ErrorAction SilentlyContinue).DisplayRoot){
   '{0}  свободно {1:N1} из {2:N0} ГБ' -f $d.Name,($d.AvailableFreeSpace/1GB),($d.TotalSize/1GB)
  }
 }
 (Ui SpaceInfo).Text=$drives -join '     '
}
$timer=[Windows.Threading.DispatcherTimer]::new()
$timer.Interval=[TimeSpan]::FromMilliseconds(400)
function Start-Analysis {
 if($script:worker){return}
 Show-Space
 (Ui Usage).ItemsSource=$null
 (Ui Totals).Text='Считаю размеры папок… Можно пользоваться другими разделами.'
 $script:worker=[PowerShell]::Create()
 [void]$script:worker.AddCommand((Join-Path $PSScriptRoot 'Scan.ps1'))
 $script:jobResult=$script:worker.BeginInvoke()
 (Ui ScanBtn).IsEnabled=$false
 $timer.Start()
}
function Finish-Analysis {
 if(!$script:jobResult.IsCompleted){return}
 $timer.Stop()
 try{
  $rows=@($script:worker.EndInvoke($script:jobResult) | Sort-Object Bytes -Descending)
  if($script:worker.HadErrors){throw $script:worker.Streams.Error[0]}
  (Ui Usage).ItemsSource=$rows
  $totals=foreach($group in $rows|Group-Object Kind){
   '{0}  {1:N1} ГБ' -f $group.Name,(($group.Group|Measure-Object Bytes -Sum).Sum/1GB)
  }
  (Ui Totals).Text=$totals -join '    •    '
  Report "Папок: $($rows.Count). Пропущено объектов и ссылок: $(($rows|Measure-Object Skipped -Sum).Sum)."
 }catch{(Ui Totals).Text="Ошибка анализа: $_"}
 finally{
  $script:worker.Dispose();$script:worker=$null
  (Ui ScanBtn).IsEnabled=$true
 }
}
$timer.Add_Tick({Finish-Analysis})
(Ui ScanBtn).Add_Click({Run-Ui {Start-Analysis}})
(Ui Usage).Add_SelectionChanged({
 $row=(Ui Usage).SelectedItem
 if(!$row){(Ui UsagePath).Text="";(Ui RemoveGame).IsEnabled=$false;return}
 (Ui UsagePath).Text=$row.Path
 (Ui RemoveGame).IsEnabled=[bool]($row.Id -match '^\d+$' -and $row.Id -ne '228980')
})
(Ui ShowDir).Add_Click({Run-Ui {
 $row=(Ui Usage).SelectedItem
 if(!$row -or ![IO.Directory]::Exists($row.Path)){throw 'Выберите существующую папку.'}
 Invoke-Item -LiteralPath $row.Path
}})
(Ui RemoveGame).Add_Click({Run-Ui {
 $row=(Ui Usage).SelectedItem
 if($row.Id -notmatch '^\d+$' -or $row.Id -eq '228980'){throw 'Нет установки Steam.'}
 Assert-Quiet @() $true
 $apps=[IO.Directory]::GetParent($row.Path).Parent.FullName
 $raw=[IO.File]::ReadAllText("$apps\appmanifest_$($row.Id).acf")
 if($raw -notmatch '"appid"\s+"(\d+)"' -or $Matches[1] -ne $row.Id -or $raw -notmatch '"installdir"\s+"([^"]+)"' -or $Matches[1] -ne $row.Title){throw 'Обновите список установок.'}
 if(Confirm "Удалить $($row.Title) через Steam? Файлы внутри папки игры могут быть потеряны.`n$($row.Path)"){
  Start-Process "steam://uninstall/$($row.Id)"
  Report 'Проверьте запрос Steam. После завершения повторите анализ.'
 }
}})
$w.Add_Closed({$timer.Stop();if($script:worker){$script:worker.Stop();$script:worker.Dispose()}})


