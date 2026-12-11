#Requires -Version 5.1
# Library: inventory and exact, reversible startup-entry changes. Never executes an entry.
function Get-SystemHash([string]$Text) {
    $sha=[Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)))).Replace('-','').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
function Initialize-SystemStore {
    if (-not $script:SystemStore) { $script:SystemStore=Join-Path $env:ProgramData 'SIMRACE-SystemManagement' }
    if (-not (Test-Path -LiteralPath $script:SystemStore)) { New-Item $script:SystemStore -ItemType Directory -Force | Out-Null }
    $item=Get-Item -LiteralPath $script:SystemStore
    $existingAcl=Get-Acl -LiteralPath $script:SystemStore
    if($existingAcl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin 'S-1-5-18','S-1-5-32-544'){throw 'Небезопасный владелец папки системного управления. Данные не приняты.'}
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Папка системного управления перенаправлена. Операция отклонена.' }
    $acl=New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true,$false)
    $acl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
    foreach($sid in 'S-1-5-18','S-1-5-32-544') {
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new($sid),'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
    }
    Set-Acl -LiteralPath $script:SystemStore -AclObject $acl
    foreach($child in Get-ChildItem -LiteralPath $script:SystemStore -Force){
        if($child.PSIsContainer -or ($child.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Неожиданная вложенная папка или перенаправление в хранилище'}
        if((Get-Acl -LiteralPath $child.FullName).GetOwner([Security.Principal.SecurityIdentifier]).Value -notin 'S-1-5-18','S-1-5-32-544'){throw 'Непроверенный файл в хранилище системного управления'}
        $fileAcl=New-Object Security.AccessControl.FileSecurity
        $fileAcl.SetAccessRuleProtection($true,$false);$fileAcl.SetOwner([Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'))
        foreach($sid in 'S-1-5-18','S-1-5-32-544'){$fileAcl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new($sid),'FullControl','Allow'))}
        Set-Acl -LiteralPath $child.FullName -AclObject $fileAcl
    }
}
function Assert-StartupSafePath([string]$Path) {
    if($Path.StartsWith('\\')){throw 'Сетевые папки Startup не изменяются'}
    $current=$Path
    if(-not (Test-Path -LiteralPath $current)){$current=Split-Path -Parent $current}
    while($current){
        $item=Get-Item -LiteralPath $current -Force
        if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Путь Startup содержит перенаправление'}
        $parent=Split-Path -Parent $current
        if($parent -eq $current){break};$current=$parent
    }
}

function Expand-StartupPath([string]$Text,[string]$Profile) {
    if ($Profile) {
        $Text=[regex]::Replace($Text,'(?i)%USERPROFILE%',[Text.RegularExpressions.MatchEvaluator]{param($m)$Profile})
        $app=Join-Path $Profile 'AppData\Roaming';$local=Join-Path $Profile 'AppData\Local'
        $Text=[regex]::Replace($Text,'(?i)%APPDATA%',[Text.RegularExpressions.MatchEvaluator]{param($m)$app})
        $Text=[regex]::Replace($Text,'(?i)%LOCALAPPDATA%',[Text.RegularExpressions.MatchEvaluator]{param($m)$local})
    }
    return [Environment]::ExpandEnvironmentVariables($Text)
}
function Get-StartupExecutable([string]$Command,[string]$Profile='') {
    $command=Expand-StartupPath $Command $Profile
    $exe=''
    if ($command -match '^\s*"([^"]+\.exe)"(?:\s|$)') { $exe=$matches[1] }
    elseif ($command -match '^\s*([^\s"]+\.exe)(?:\s|$)') { $exe=$matches[1] }
    if ($exe -notmatch '^[a-zA-Z]:\\' -or $exe -match '%') { return '' }
    try { return [IO.Path]::GetFullPath($exe) } catch { return '' }
}
function New-StartupEntry($Record) {
    $record=[pscustomobject]$Record
    $record | Add-Member NoteProperty id (Get-SystemHash "$($record.source)|$($record.location)|$($record.name)") -Force
    $record | Add-Member NoteProperty fingerprint (Get-SystemHash "$($record.id)|$($record.command)|$($record.state)|$($record.signature)") -Force
    return $record
}
function Get-StartupProfiles {
    $base=[Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList')
    try {
        foreach($sid in $base.GetSubKeyNames() | Where-Object { $_ -match '^S-1-5-21-' }) {
            $key=$base.OpenSubKey($sid)
            try { [pscustomobject]@{sid=$sid;path=[Environment]::ExpandEnvironmentVariables([string]$key.GetValue('ProfileImagePath'))} }
            finally { $key.Dispose() }
        }
    } finally { if($base){$base.Dispose()} }
}
function Get-StartupTaskSignature([string]$Xml) {
    [xml]$doc=$Xml
    $enabled=$doc.SelectSingleNode("/*[local-name()='Task']/*[local-name()='Settings']/*[local-name()='Enabled']")
    if($enabled){[void]$enabled.ParentNode.RemoveChild($enabled)}
    return Get-SystemHash $doc.OuterXml
}
function Get-StartupApproval([string]$Hive,[string]$Prefix,[string]$Group,[string]$Name) {
    $base=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$Hive,[Microsoft.Win32.RegistryView]::Registry64)
    try {
        $key=$base.OpenSubKey("${Prefix}Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\$Group")
        if(-not $key){return 'enabled'}
        try{$value=$key.GetValue($Name);if($null -eq $value){return 'enabled'};if($value -isnot [byte[]] -or $value.Length -lt 12){return 'unknown'};if($value[0] -in 3,7){return 'disabled'};if($value[0] -in 2,6){return 'enabled'};return 'unknown'}finally{$key.Dispose()}
    }catch{return 'unknown'}finally{$base.Dispose()}
}
function Get-StartupInventory {
    $entries=[Collections.Generic.List[object]]::new();$warnings=[Collections.Generic.List[string]]::new()
    $profiles=@(Get-StartupProfiles)
    $views=@('Registry64','Registry32');if(-not [Environment]::Is64BitOperatingSystem){$views=@('Registry32')}
    $scopes=@([pscustomobject]@{hive='LocalMachine';prefix='';profile='';label='Все пользователи'})
    foreach($startupProfile in $profiles) {
        $loaded=[Microsoft.Win32.Registry]::Users.OpenSubKey($startupProfile.sid)
        if($loaded){$loaded.Dispose();$scopes += [pscustomobject]@{hive='Users';prefix="$($startupProfile.sid)\";profile=$startupProfile.path;label=$startupProfile.sid}}
        else{$warnings.Add("Run-параметры профиля $($startupProfile.sid) недоступны: профиль не загружен. Папка Startup проверяется отдельно.")}
    }
    foreach($scope in $scopes){foreach($view in $views){
        if($scope.hive -eq 'Users' -and [Environment]::Is64BitOperatingSystem -and $view -eq 'Registry32'){continue} # HKCU Run is shared between views.
        $base=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$scope.hive,[Microsoft.Win32.RegistryView]$view)
        try {foreach($kind in 'Run','RunOnce'){
            $path="$($scope.prefix)Software\Microsoft\Windows\CurrentVersion\$kind";$key=$base.OpenSubKey($path)
            if(-not $key){continue}
            try {foreach($name in $key.GetValueNames()){
                $value=$key.GetValue($name,$null,'DoNotExpandEnvironmentNames');$command=[string]$value
                $exe=Get-StartupExecutable $command $scope.profile
                $approval=Get-StartupApproval $scope.hive $scope.prefix $(if($view -eq 'Registry32' -and $scope.hive -eq 'LocalMachine'){'Run32'}else{'Run'}) $name
                $reason=$(if($kind -eq 'RunOnce'){'Разовый запуск RunOnce: только просмотр'}elseif(-not $exe){'Неоднозначная команда или оболочка: только просмотр'}else{''})
                if($approval -ne 'enabled'){$reason='Отключено или неопределённо в StartupApproved: только просмотр, без нашей резервной копии'}
                $entries.Add((New-StartupEntry @{source='Run';location="$($scope.hive)/$view/$path";name=$name;command=$command;program=$exe;state=$approval;supported=($reason -eq '');reason=$reason;signature=$key.GetValueKind($name).ToString();hive=$scope.hive;view=$view;key=$path;profile=$scope.profile;value=$value}))
            }}finally{$key.Dispose()}
        }}catch{$warnings.Add("Не прочитан $($scope.label), $view`: $($_.Exception.Message)")}finally{$base.Dispose()}
    }}
    $folders=@([pscustomobject]@{path=[Environment]::GetFolderPath('CommonStartup');profile=''})
    foreach($p in $profiles){$folders += [pscustomobject]@{path=(Join-Path $p.path 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup');profile=$p.path}}
    foreach($folder in $folders){
        if(-not $folder.path -or -not (Test-Path -LiteralPath $folder.path)){continue}
        try {
            Assert-StartupSafePath $folder.path
            foreach($file in Get-ChildItem -LiteralPath $folder.path -File -Force | Where-Object {$_.Name -ne 'desktop.ini'}) {
                $command=$file.FullName;$exe='';$reason='';$shell=$null;$shortcut=$null
                if($file.Attributes -band [IO.FileAttributes]::ReparsePoint){$reason='Перенаправленный файл: только просмотр'}
                elseif($file.Extension -ieq '.lnk'){
                    try{$shell=New-Object -ComObject WScript.Shell;$shortcut=$shell.CreateShortcut($file.FullName);$command='"'+$shortcut.TargetPath+'" '+$shortcut.Arguments;$exe=Get-StartupExecutable $command $folder.profile}
                    finally{if($shortcut){[void][Runtime.InteropServices.Marshal]::ReleaseComObject($shortcut)};if($shell){[void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)}}
                }elseif($file.Extension -ieq '.exe'){$exe=$file.FullName}
                if(-not $exe -and -not $reason){$reason='Команда не является однозначным EXE: только просмотр'}
                $sid=@($profiles|Where-Object{$_.path -eq $folder.profile}|Select-Object -First 1).sid
                $approval=Get-StartupApproval $(if($folder.profile){'Users'}else{'LocalMachine'}) $(if($sid){"$sid\"}else{''}) 'StartupFolder' $file.Name
                if($approval -ne 'enabled'){$reason='Отключено или неопределённо в StartupApproved: только просмотр'}
                $entries.Add((New-StartupEntry @{source='Startup';location=$file.FullName;name=$file.Name;command=$command;program=$exe;state=$approval;supported=(-not $reason);reason=$reason;signature=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash;profile=$folder.profile}))
            }
        }catch{$warnings.Add("Startup $($folder.path): $($_.Exception.Message)")}
    }
    try {foreach($task in Get-ScheduledTask -ErrorAction Stop){
        $startup=@($task.Triggers | Where-Object { $_.CimClass.CimClassName -in 'MSFT_TaskLogonTrigger','MSFT_TaskBootTrigger' })
        if(-not $startup.Count){continue}
        $actions=@($task.Actions);$command=(@($actions|ForEach-Object{'"'+$_.Execute+'" '+$_.Arguments}) -join ' ; ')
        $exe=$(if($actions.Count -eq 1){Get-StartupExecutable $command}else{''})
        $reason=$(if($actions.Count -ne 1 -or $startup.Count -ne @($task.Triggers).Count){'Задание имеет другие действия/триггеры: только просмотр'}elseif(-not $exe){'Обработчик или неоднозначный путь задания: только просмотр'}else{''})
        if($task.TaskPath.StartsWith('\Microsoft\',[StringComparison]::OrdinalIgnoreCase) -or $task.TaskPath.StartsWith('\SIMRACE\',[StringComparison]::OrdinalIgnoreCase) -or $task.TaskName -eq 'SIMRACE-WindowsUpdateLock'){$reason='Системное задание Windows или управления клубом: только просмотр'}
        $xml=Export-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath
        $signature=Get-StartupTaskSignature $xml
        $entries.Add((New-StartupEntry @{source='Task';location=($task.TaskPath+$task.TaskName);name=$task.TaskName;command=$command;program=$exe;state=$(if($task.Settings.Enabled){'enabled'}else{'disabled'});supported=(-not $reason);reason=$reason;signature=$signature;taskName=$task.TaskName;taskPath=$task.TaskPath;xml=$xml}))
    }}catch{$warnings.Add("Задания: $($_.Exception.Message)")}
    try {foreach($service in Get-CimInstance Win32_Service -OperationTimeoutSec 4 -ErrorAction Stop){
        $entries.Add((New-StartupEntry @{source='Service';location=$service.Name;name=$service.DisplayName;command=$service.PathName;program=(Get-StartupExecutable $service.PathName);state=$service.StartMode;supported=$false;reason='Служба Windows: управление как программой автозапуска запрещено';signature=''}))
    }}catch{$warnings.Add('Не удалось получить список служб Windows')}
    if($script:SystemStore -and (Test-Path -LiteralPath $script:SystemStore)){foreach($file in Get-ChildItem -LiteralPath $script:SystemStore -Filter 'startup-*.clixml' -File){
        try{
            $saved=Import-Clixml -LiteralPath $file.FullName
            if($saved.computer -cne $env:COMPUTERNAME -or $saved.phase -notin 'prepared','disabled'){continue}
            if(-not @($entries|Where-Object{$_.id -ceq $saved.entry.id}).Count){
                $row=$saved.entry;$row.state='disabled';$row.supported=$true;$row.reason='Есть сохранённая конфигурация';$row.fingerprint=Get-SystemHash "$($row.id)|disabled|$($row.signature)";$entries.Add($row)
            }
        }catch{$warnings.Add('Повреждена одна из резервных записей автозапуска')}
    }}
    return @{entries=@($entries.ToArray());warnings=@($warnings.ToArray());observedAt=[datetime]::UtcNow.ToString('o')}
}
function Get-PublicStartupEntry($Entry) {
    $restore=$false
    if($script:SystemStore -and $Entry.id -match '^[a-f0-9]{64}$'){
        $file=Join-Path $script:SystemStore "startup-$($Entry.id).clixml"
        if(Test-Path -LiteralPath $file){try{$backup=Import-Clixml -LiteralPath $file;$restore=$backup.computer -ceq $env:COMPUTERNAME -and $backup.phase -in 'prepared','disabled' -and $backup.entry.signature -ceq $Entry.signature}catch{}}
    }
    return @{canRestore=$restore;id=$Entry.id;fingerprint=$Entry.fingerprint;source=$Entry.source;location=$Entry.location;name=$Entry.name;command=$Entry.command;program=$Entry.program;state=$Entry.state;supported=[bool]$Entry.supported;reason=$Entry.reason}
}
function Save-StartupBackup($Record) {
    $file=Join-Path $script:SystemStore "startup-$($Record.entry.id).clixml"
    $Record | Export-Clixml -LiteralPath "$file.new" -Depth 12
    Move-Item -LiteralPath "$file.new" -Destination $file -Force
}
function Set-StartupEntryState($Expected,[bool]$Enable) {
    if($Expected.id -notmatch '^[a-f0-9]{64}$'){throw 'Неверный идентификатор записи'}
    $current=@((Get-StartupInventory).entries | Where-Object {$_.id -ceq $Expected.id})
    if($current.Count -ne 1 -or $current[0].fingerprint -cne $Expected.fingerprint){throw 'Запись изменилась после просмотра. Получи новый список.'}
    $entry=$current[0]
    if(-not $entry.supported -or $entry.source -notin 'Run','Startup','Task'){throw 'Этот источник не поддерживает изменение'}
    Initialize-SystemStore
    $file=Join-Path $script:SystemStore "startup-$($entry.id).clixml"
    $saved=$null
    if(Test-Path -LiteralPath $file){$saved=Import-Clixml -LiteralPath $file;if($saved.computer -cne $env:COMPUTERNAME -or $saved.entry.id -cne $entry.id){throw 'Резервная запись принадлежит другому ПК'}}
    if($Enable -and -not $saved){throw 'Нет исходной конфигурации для восстановления'}
    if(-not $Enable -and $entry.state -eq 'disabled'){return 'Уже отключено'}
    if($Enable -and $entry.state -eq 'enabled'){if($entry.command -cne $saved.entry.command -or $entry.signature -cne $saved.entry.signature){throw 'Исходная запись заменена другой конфигурацией'};return 'Уже восстановлено'}
    if($Enable -and $entry.signature -cne $saved.entry.signature){throw 'Конфигурация изменилась после отключения. Восстановление отменено'}
    if(-not $Enable){
        if($saved -and $saved.phase -in 'prepared','disabled' -and ($entry.command -cne $saved.entry.command -or $entry.signature -cne $saved.entry.signature)){throw 'Сначала восстанови предыдущую конфигурацию'}
        $saved=[pscustomobject]@{computer=$env:COMPUTERNAME;entry=$entry;phase='prepared';savedAt=[datetime]::UtcNow.ToString('o')}
        Save-StartupBackup $saved
    }
    $original=$saved.entry
    switch($entry.source){
        Run {
            $base=[Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]$original.hive,[Microsoft.Win32.RegistryView]$original.view)
            try{
                if($original.hive -eq 'Users'){$sidRoot=$base.OpenSubKey(($original.key -split '\\')[0]);if(-not $sidRoot){throw 'Профиль пользователя не загружен. Run не изменён.'};$sidRoot.Dispose()}
                $key=$base.OpenSubKey($original.key,$true)
                if(-not $key){if(-not $Enable){throw 'Ключ Run исчез'};$key=$base.CreateSubKey($original.key)}
                try{
                    if($Enable){if($key.GetValueNames() -contains $original.name){throw 'Имя Run уже занято'};$key.SetValue($original.name,$original.value,[Microsoft.Win32.RegistryValueKind]$original.signature)}
                    else{if([string]$key.GetValue($original.name,$null,'DoNotExpandEnvironmentNames') -cne [string]$original.value -or $key.GetValueKind($original.name).ToString() -cne $original.signature){throw 'Run изменился перед записью'};$key.DeleteValue($original.name,$true)}
                }finally{$key.Dispose()}
            }finally{$base.Dispose()}
        }
        Startup {
            Assert-StartupSafePath $original.location
            $backup=Join-Path $script:SystemStore "startup-$($entry.id).bin"
            if($Enable){
                if(Test-Path -LiteralPath $original.location){throw 'Путь Startup уже занят'}
                if(-not (Test-Path -LiteralPath $backup) -or (Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash -cne $original.signature){throw 'Резервный файл Startup отсутствует или изменён'}
                Move-Item -LiteralPath $backup -Destination $original.location
            }else{
                if(Test-Path -LiteralPath $backup){throw 'Резервный путь уже занят'}
                Move-Item -LiteralPath $original.location -Destination $backup
                if((Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash -cne $original.signature){throw 'Файл Startup изменился при отключении'}
            }
        }
        Task {
            if((Get-StartupTaskSignature (Export-ScheduledTask -TaskName $original.taskName -TaskPath $original.taskPath)) -cne $original.signature){throw 'Задание изменилось перед записью'}
            if($Enable){Enable-ScheduledTask -TaskName $original.taskName -TaskPath $original.taskPath|Out-Null}
            else{Disable-ScheduledTask -TaskName $original.taskName -TaskPath $original.taskPath|Out-Null}
        }
    }
    $verify=@((Get-StartupInventory).entries | Where-Object {$_.id -ceq $entry.id})
    $wanted=$(if($Enable){'enabled'}else{'disabled'})
    if($verify.Count -ne 1 -or $verify[0].state -ne $wanted){throw 'Изменение не подтверждено повторным чтением'}
    if($Enable -and ($verify[0].command -cne $original.command -or $verify[0].signature -cne $original.signature)){throw 'Восстановленная конфигурация не совпадает с исходной'}
    $saved.phase=$(if($Enable){'restored'}else{'disabled'});Save-StartupBackup $saved
    return $(if($Enable){'Восстановлено и проверено'}else{'Отключено и проверено'})
}
