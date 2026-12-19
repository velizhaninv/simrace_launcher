$ErrorActionPreference='Stop'
if(!('DiskUsage' -as [type])){Add-Type -Path "$PSScriptRoot\DiskUsage.cs"}
$docs=[Environment]::GetFolderPath('MyDocuments')
function Measure-Folder($kind,$title,$path,$id=''){
 if(!$path -or ![IO.Directory]::Exists($path)){return}
 $m=[DiskUsage]::Measure($path)
 [pscustomobject]@{Kind=$kind;Title=$title;Path=$path;Bytes=$m[0];Skipped=$m[1];Id=$id;Size=$(if($m[0] -ge 1GB){'{0:N1} ГБ' -f ($m[0]/1GB)}else{'{0:N1} МБ' -f ($m[0]/1MB)})}
}
$steam=(Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
if(!$steam){$steam="${env:ProgramFiles(x86)}\Steam"}
$libs=@([IO.Path]::GetFullPath($steam))
$vdf=Join-Path $steam 'steamapps\libraryfolders.vdf'
if(Test-Path -LiteralPath $vdf){
 foreach($line in [IO.File]::ReadLines($vdf)){
  if($line -match '^\s*"path"\s+"([^"]+)"'){
   $lib=$Matches[1].Replace('\\','\')
   if($lib -match '^[A-Za-z]:\\' -and $lib -notin $libs){$libs+=$lib}
  }
 }
}
foreach($lib in $libs){
 $apps=Join-Path $lib 'steamapps'
 if(![IO.Directory]::Exists("$apps\common")){continue}
 $known=@{}
 foreach($manifest in Get-ChildItem -LiteralPath $apps -Filter 'appmanifest_*.acf' -File){
  $raw=[IO.File]::ReadAllText($manifest.FullName)
  if($manifest.BaseName -notmatch '^appmanifest_(\d+)$'){continue}
  $id=$Matches[1]
  if($raw -match '"appid"\s+"(\d+)"' -and $Matches[1] -eq $id -and $raw -match '"installdir"\s+"([^"]+)"'){$known[$Matches[1]]=$id}
 }
 foreach($folder in Get-ChildItem -LiteralPath "$apps\common" -Directory){
  $id=$known[$folder.Name]
  $kind=if($id){'Steam'}else{'Без манифеста'}
  Measure-Folder $kind $folder.Name $folder.FullName $id
 }
 Measure-Folder 'Кэш' 'Шейдеры Steam' "$apps\shadercache"
 Measure-Folder 'Загрузки' 'Steam' "$apps\downloading"
 Measure-Folder 'Моды' 'Steam Workshop' "$apps\workshop\content"
}
foreach($game in Get-ChildItem -LiteralPath $docs -Directory){
 foreach($sub in 'replay','replays','savegame\replays','Media\replays'){
  Measure-Folder 'Реплеи' $game.Name "$($game.FullName)\$sub"
 }
}
Measure-Folder 'Игра' 'DiRT Rally 2.0' 'C:\DiRT Rally 2 0 Game of the Year Edition'
Measure-Folder 'Кэш' 'DirectX' "$env:LOCALAPPDATA\D3DSCache"
Measure-Folder 'Кэш' 'NVIDIA' "$env:LOCALAPPDATA\NVIDIA\DXCache"
Measure-Folder 'Кэш' 'ETS2' "$docs\Euro Truck Simulator 2\cache"
Measure-Folder 'Временные' 'Профиль Windows' $env:TEMP
Measure-Folder 'Временные' 'Windows' "$env:windir\Temp"
Measure-Folder 'Копии' 'SIMRACE Service' "$env:LOCALAPPDATA\SIMRACE\Service\Backups"
Measure-Folder 'Видео' 'Записи игр' "$HOME\Videos\Captures"
Measure-Folder 'Корзина' 'Текущий пользователь' ($env:SystemDrive+'\$Recycle.Bin\'+[Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
