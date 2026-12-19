#Requires -Version 5.1
# Local Content Manager presets. No network listener and no launcher installation.
Set-StrictMode -Version 2

function Get-AcFullPath([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { throw 'Путь не указан.' }
    $full=[IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($Path))
    if ($full -eq [IO.Path]::GetPathRoot($full)) { return $full }
    $full.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
}

function Assert-AcPlainPath([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    while ($null -ne $item) {
        if (($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "Ссылки и junction не поддерживаются: $($item.FullName)"
        }
        if ($item -is [IO.FileInfo]) { $item = $item.Directory } else { $item = $item.Parent }
    }
}

function Get-AcHash([byte[]]$Bytes) {
    $sha = [Security.Cryptography.SHA256]::Create()
    try { [Convert]::ToBase64String($sha.ComputeHash($Bytes)) } finally { $sha.Dispose() }
}

function Read-AcText([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    $skip = 0
    $encoding = New-Object Text.UTF8Encoding($false, $true)
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 239 -and $bytes[1] -eq 187 -and $bytes[2] -eq 191) {
        $skip = 3; $encoding = New-Object Text.UTF8Encoding($true, $true)
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 255 -and $bytes[1] -eq 254) {
        $skip = 2; $encoding = [Text.Encoding]::Unicode
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 254 -and $bytes[1] -eq 255) {
        $skip = 2; $encoding = [Text.Encoding]::BigEndianUnicode
    }
    try { $text = $encoding.GetString($bytes, $skip, $bytes.Length - $skip) }
    catch {
        if ($skip -ne 0) { throw }
        $encoding = [Text.Encoding]::GetEncoding(1251)
        $text = $encoding.GetString($bytes)
    }
    [pscustomobject]@{ Path=$Path; Text=$text; Encoding=$encoding; HasBom=($skip -gt 0); Hash=(Get-AcHash $bytes); Bytes=$bytes }
}

function ConvertTo-AcBytes($Document, [string]$Text) {
    [byte[]]$body = $Document.Encoding.GetBytes($Text)
    if ($Document.HasBom) { return ,([byte[]]($Document.Encoding.GetPreamble() + $body)) }
    return ,$body
}

function Get-AcIniValue([string]$Text, [string]$Section, [string]$Key) {
    $inSection = $false; $found = @()
    foreach ($line in [regex]::Split($Text, '\r\n|\n|\r')) {
        if ($line -match '^\s*\[([^\]]+)\]') { $inSection = $Matches[1].Trim() -ieq $Section; continue }
        if ($inSection -and $line -match ('^\s*' + [regex]::Escape($Key) + '\s*=(.*)$')) { $found += $Matches[1].Trim() }
    }
    if ($found.Count -gt 1) { throw "Повторяется [$Section] $Key. Исправьте конфигурацию в CM." }
    if ($found.Count -eq 1) { return $found[0] }
    return $null
}

function Set-AcIniValue([string]$Text, [string]$Section, [string]$Key, [string]$Value) {
    if ($Value -match '[\r\n\x00]') { throw 'Недопустимый перевод строки в названии.' }
    $inSection=$false; $count=0
    $parts=[regex]::Split($Text, '(\r\n|\n|\r)')
    for ($i=0; $i -lt $parts.Length; $i+=2) {
        if ($parts[$i] -match '^\s*\[([^\]]+)\]') { $inSection=$Matches[1].Trim() -ieq $Section; continue }
        if ($inSection -and $parts[$i] -match ('^(\s*' + [regex]::Escape($Key) + '\s*=).*$')) {
            $parts[$i]=$Matches[1]+$Value; $count++
        }
    }
    if ($count -ne 1) { throw "Ожидался один ключ [$Section] $Key, найдено: $count." }
    $parts -join ''
}

function Get-AcComputerNumber([string]$ComputerName = $env:COMPUTERNAME) {
    if ($ComputerName -match '(?:^|[-_])([0-9]{1,3})$') { return $Matches[1] }
    ''
}

function Get-AcNumberedName([string]$Name, [string]$Number, [bool]$AppendMissing=$false) {
    if ($Number -notmatch '^[0-9]{1,3}$') { throw 'Введите номер ПК: от 1 до 999.' }
    if ([int]$Number -lt 1) { throw 'Номер ПК должен быть больше нуля.' }
    $clean=$Name.TrimEnd()
    if ($clean -match '\s+[0-9]+$') { return [regex]::Replace($clean, '\s+[0-9]+$', ' '+$Number) }
    if ($AppendMissing -and $clean.Length -gt 0) { return $clean+' '+$Number }
    $Name
}

# CM's Values.data uses version 1 (base64 values) or 2 (escaped values),
# optionally Deflate or LZF. Read only the two path keys; never modify this file.
function Expand-AcCmStorage([byte[]]$Bytes) {
    if ($Bytes.Length -eq 0) { return '' }
    if ($Bytes[0] -eq 11) {
        $output=New-Object 'System.Collections.Generic.List[byte]'; $i=1
        while ($i -lt $Bytes.Length) {
            $control=[int]$Bytes[$i]; $i++
            if ($control -lt 32) {
                $length=$control+1
                if ($i+$length -gt $Bytes.Length) { throw 'Повреждён Values.data (LZF).' }
                for ($n=0; $n -lt $length; $n++) { $output.Add($Bytes[$i]); $i++ }
            } else {
                $length=$control -shr 5; $offset=($control -band 31) -shl 8
                if ($length -eq 7) { if ($i -ge $Bytes.Length) { throw 'LZF length' }; $length += $Bytes[$i]; $i++ }
                if ($i -ge $Bytes.Length) { throw 'LZF offset' }
                $offset += $Bytes[$i]; $i++; $source=$output.Count-$offset-1; $length+=2
                if ($source -lt 0) { throw 'LZF reference' }
                for ($n=0; $n -lt $length; $n++) { $output.Add($output[$source+$n]) }
            }
            if ($output.Count -gt 16777216) { throw 'Values.data слишком большой.' }
        }
        return [Text.Encoding]::UTF8.GetString($output.ToArray())
    }
    if ($Bytes[0] -eq 0 -or ($Bytes[0] -ne 118)) {
        $stream=New-Object IO.MemoryStream(,$Bytes)
        if ($Bytes[0] -eq 0) { $stream.Position=1 }
        $inflate=New-Object IO.Compression.DeflateStream($stream, [IO.Compression.CompressionMode]::Decompress)
        $out=New-Object IO.MemoryStream
        try {
            $buffer=New-Object byte[] 8192
            while (($read=$inflate.Read($buffer,0,$buffer.Length)) -gt 0) {
                $out.Write($buffer,0,$read)
                if ($out.Length -gt 16777216) { throw 'Values.data слишком большой.' }
            }
            return [Text.Encoding]::UTF8.GetString($out.ToArray())
        } finally { $inflate.Dispose(); $stream.Dispose(); $out.Dispose() }
    }
    [Text.Encoding]::UTF8.GetString($Bytes)
}

function Read-AcCmPaths([string]$DataDirectory) {
    $result=@{}
    $file=Join-Path $DataDirectory 'Values.data'
    if (-not [IO.File]::Exists($file)) { return $result }
    if ((Get-Item -LiteralPath $file).Length -gt 16777216) { throw 'Values.data слишком большой.' }
    $text=Expand-AcCmStorage ([IO.File]::ReadAllBytes($file))
    if ($text -notmatch '^version: ([12])(?:\r?\n|$)') { throw 'Неизвестная версия Values.data.' }
    $version=$Matches[1]
    foreach ($line in [regex]::Split($text, '\r?\n')) {
        $pair=$line -split "`t",2
        if ($pair.Count -ne 2 -or $pair[0] -notin @('_ac_root','Settings.OnlineSettings.ServerPresetsDirectory')) { continue }
        if ($version -eq '1') { $value=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($pair[1])) }
        else {
            $value=[regex]::Replace($pair[1], '\\[\\nrt]', { param($m)
                switch ($m.Value) { '\\' { '\' }; '\n' { "`n" }; '\r' { "`r" }; '\t' { "`t" } }
            })
        }
        $result[$pair[0]]=$value
    }
    $result
}

function Find-AcInstallation([string]$SavedRoot='', [string]$SavedCm='') {
    $roots=New-Object 'System.Collections.Generic.List[string]'
    $cm=$SavedCm; $custom=''; $notes=New-Object 'System.Collections.Generic.List[string]'
    if ($SavedRoot) { $roots.Add($SavedRoot) }
    if (-not $cm -or -not [IO.File]::Exists($cm)) {
        foreach ($p in @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '(?i)content.?manager' })) {
            try { if ($p.Path) { $cm=$p.Path; break } } catch { }
        }
    }
    # CM is portable; check ordinary file locations and shortcut targets.
    if (-not $cm -or -not [IO.File]::Exists($cm)) {
        $locations=@([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory'), (Join-Path $env:USERPROFILE 'Downloads'))
        foreach ($location in $locations) {
            foreach ($name in @('Content Manager.exe','ContentManager.exe','CM.exe')) {
                $candidate=Join-Path $location $name
                if ([IO.File]::Exists($candidate)) { $cm=$candidate; break }
            }
            if ([IO.File]::Exists($cm)) { break }
            $shell=$null
            try {
                $shell=New-Object -ComObject WScript.Shell
                foreach ($link in @(Get-ChildItem -LiteralPath $location -Filter '*.lnk' -ErrorAction SilentlyContinue)) {
                    $target=$shell.CreateShortcut($link.FullName).TargetPath
                    if (($link.BaseName -match '(?i)content.?manager' -or [IO.Path]::GetFileName($target) -match '(?i)content.?manager') -and [IO.File]::Exists($target)) { $cm=$target; break }
                }
            } catch { } finally { if ($null -ne $shell) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell); $shell=$null } }
        }
    }
    $dataDirs=@((Join-Path $env:LOCALAPPDATA 'AcTools Content Manager'))
    if ([IO.File]::Exists($cm)) {
        $dir=[IO.Path]::GetDirectoryName($cm)
        $dataDirs=@((Join-Path $dir ([IO.Path]::GetFileName($cm)+' Data')), (Join-Path $dir 'Data'))+$dataDirs
        $roots.Add($dir)
    }
    foreach ($dir in $dataDirs) {
        try {
            $paths=Read-AcCmPaths $dir
            if ($paths.ContainsKey('_ac_root')) { $roots.Add($paths['_ac_root']) }
            if (-not $custom -and $paths.ContainsKey('Settings.OnlineSettings.ServerPresetsDirectory')) { $custom=$paths['Settings.OnlineSettings.ServerPresetsDirectory'] }
        } catch { $notes.Add("Настройки CM: $($_.Exception.Message) Папку можно выбрать вручную.") }
    }
    $steamPaths=New-Object 'System.Collections.Generic.List[string]'
    foreach ($reg in @('HKCU:\Software\Valve\Steam','HKLM:\SOFTWARE\WOW6432Node\Valve\Steam','HKLM:\SOFTWARE\Valve\Steam')) {
        $value=Get-ItemProperty -LiteralPath $reg -ErrorAction SilentlyContinue
        if ($null -ne $value) {
            foreach ($key in @('SteamPath','InstallPath')) {
                if ($value.PSObject.Properties[$key] -and $value.$key) { $steamPaths.Add([string]$value.$key) }
            }
        }
    }
    $reg=Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Steam App 244210' -ErrorAction SilentlyContinue
    if ($null -ne $reg -and $reg.PSObject.Properties['InstallLocation']) { $roots.Add([string]$reg.InstallLocation) }
    foreach ($steam in @($steamPaths | Select-Object -Unique)) {
        $libraries=@($steam)
        $vdf=Join-Path $steam 'steamapps\libraryfolders.vdf'
        if ([IO.File]::Exists($vdf)) {
            foreach ($m in [regex]::Matches([IO.File]::ReadAllText($vdf), '"(?:path|[0-9]+)"\s*"([^"\r\n]+)"')) {
                $libraries+=$m.Groups[1].Value.Replace('\\','\')
            }
        }
        foreach ($library in $libraries) {
            $roots.Add((Join-Path $library 'steamapps\common\assettocorsa'))
            $manifest=Join-Path $library 'steamapps\appmanifest_244210.acf'
            if ([IO.File]::Exists($manifest) -and [IO.File]::ReadAllText($manifest) -match '"installdir"\s*"([^"\r\n]+)"') {
                $roots.Add((Join-Path $library ('steamapps\common\'+$Matches[1])))
            }
        }
    }
    $game=''
    foreach ($candidate in $roots) {
        try { if ([IO.File]::Exists((Join-Path $candidate 'server\acServer.exe'))) { $game=Get-AcFullPath $candidate; break } } catch { }
    }
    $presets=''
    if ($custom -and [IO.Directory]::Exists($custom)) { $presets=Get-AcFullPath $custom }
    elseif ($game) { $presets=Join-Path $game 'server\presets' }
    [pscustomobject]@{ GameRoot=$game; CmPath=$cm; PresetsRoot=$presets; Notes=@($notes.ToArray()) }
}

function Assert-AcPreset($Preset) {
    $root=Get-AcFullPath $Preset.Root
    $dir=Get-AcFullPath $Preset.Directory
    if ([IO.Path]::GetDirectoryName($dir) -ine $root -or [IO.Path]::GetFileName($dir).StartsWith('.')) { throw 'Папка не является непосредственным пресетом выбранного каталога.' }
    if ((Get-AcFullPath $Preset.Config) -ine (Join-Path $dir 'server_cfg.ini')) { throw 'Неверный путь конфигурации.' }
    Assert-AcPlainPath $Preset.Config
    Assert-AcPlainPath $dir
}

function Get-AcPresets([string]$Root) {
    if (-not $Root -or -not [IO.Directory]::Exists($Root)) { return }
    $Root=Get-AcFullPath $Root
    Assert-AcPlainPath $Root
    foreach ($dir in @(Get-ChildItem -LiteralPath $Root -Directory -Force | Where-Object { -not $_.Name.StartsWith('.') } | Sort-Object Name)) {
        $cfg=Join-Path $dir.FullName 'server_cfg.ini'
        if (-not [IO.File]::Exists($cfg)) { continue }
        $errorText=''; $name=$dir.Name; $doc=$null; $track=''; $tcp=''; $udp=''; $http=''
        try {
            Assert-AcPlainPath $cfg
            $doc=Read-AcText $cfg
            $wire=Get-AcIniValue $doc.Text 'SERVER' 'NAME'
            if ([string]::IsNullOrWhiteSpace($wire)) { throw 'В [SERVER] отсутствует NAME.' }
            $cmName=Get-AcIniValue $doc.Text '__CM_SERVER' 'NAME'
            if (-not [string]::IsNullOrWhiteSpace($cmName)) { $name=$cmName } else { $name=$wire }
            $track=Get-AcIniValue $doc.Text 'SERVER' 'TRACK'
            $tcp=Get-AcIniValue $doc.Text 'SERVER' 'TCP_PORT'; $udp=Get-AcIniValue $doc.Text 'SERVER' 'UDP_PORT'; $http=Get-AcIniValue $doc.Text 'SERVER' 'HTTP_PORT'
        } catch { $errorText=$_.Exception.Message }
        [pscustomobject]@{ Root=$Root; Directory=$dir.FullName; Config=$cfg; Entry=(Join-Path $dir.FullName 'entry_list.ini'); Id=$dir.Name; Name=$name; Track=$track; Tcp=$tcp; Udp=$udp; Http=$http; Error=$errorText; Document=$doc }
    }
}

function Get-AcConfigArgument([string]$CommandLine) {
    # Windows argv: quotes around a complete argument or only its value.
    $tokens=@([regex]::Matches($CommandLine, '(?:[^\s"]+|"[^"]*")+') | ForEach-Object { $_.Value.Replace('"','') })
    for ($i=1; $i -lt $tokens.Count; $i++) {
        if ($tokens[$i] -ieq '-c' -and $i+1 -lt $tokens.Count) { return $tokens[$i+1] }
        if ($tokens[$i] -match '^-c=(.+)$') { return $Matches[1] }
    }
    ''
}

function Get-AcProcessSnapshot {
    # Failure is not an empty process list: callers must disable mutations.
    @(Get-CimInstance Win32_Process -Filter "Name='acServer.exe' OR Name='acServerWrapper.exe' OR Name='acServer_tmp.exe'" -OperationTimeoutSec 3 -ErrorAction Stop)
}

function Get-AcServerState($Preset, [string]$Executable, [object[]]$Processes) {
    $matchesList=@(); $uncertain=$false
    foreach ($process in $Processes) {
        if (-not $process.ExecutablePath -or -not $process.CommandLine) { $uncertain=$true; continue }
        if ((Get-AcFullPath $process.ExecutablePath) -ine (Get-AcFullPath $Executable)) {
            # Wrappers can own an acServer child. Do not start/modify a preset
            # while we cannot establish which config the wrapper owns.
            if ($process.Name -match '(?i)wrapper|_tmp') { $uncertain=$true }
            continue
        }
        $config=Get-AcConfigArgument $process.CommandLine
        if (-not $config -or -not [IO.Path]::IsPathRooted($config)) { $uncertain=$true; continue }
        if ((Get-AcFullPath $config) -ieq (Get-AcFullPath $Preset.Config)) { $matchesList+=,$process }
    }
    [pscustomobject]@{ Running=($matchesList.Count -gt 0); Unknown=$uncertain; Processes=@($matchesList) }
}

function Assert-AcCmClosed([string]$CmPath) {
    $names=@('Content Manager','ContentManager','Content Manager Safe')
    if ($CmPath) { $names += [IO.Path]::GetFileNameWithoutExtension($CmPath) }
    $running=@(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -in $names })
    if ($running.Count) { throw 'Закройте Content Manager перед переименованием, удалением или восстановлением: открытый редактор может перезаписать файлы.' }
}

function Assert-AcStopped($Preset, [string]$Executable) {
    $state=Get-AcServerState $Preset $Executable @(Get-AcProcessSnapshot)
    if ($state.Unknown) { throw 'Не удалось определить конфигурацию работающего acServer/обёртки. Закройте его окно или запустите панель от того же пользователя.' }
    if ($state.Running) { throw "Сначала остановите сервер: $($Preset.Name)" }
}

function New-AcRenamePlan([object[]]$Presets, [string]$Number, [bool]$AppendMissing=$false) {
    foreach ($preset in $Presets) {
        if ($preset.Error) { throw "$($preset.Id): $($preset.Error)" }
        Assert-AcPreset $preset
        $doc=Read-AcText $preset.Config
        if ($doc.Hash -ne $preset.Document.Hash) { throw 'Файл изменился. Обновите список серверов.' }
        $next=Get-AcNumberedName $preset.Name $Number $AppendMissing
        if ($next -ceq $preset.Name) { continue }
        $cmName=Get-AcIniValue $doc.Text '__CM_SERVER' 'NAME'
        $wire=Get-AcIniValue $doc.Text 'SERVER' 'NAME'
        $newWire=$next
        if (-not [string]::IsNullOrWhiteSpace($cmName)) {
            if (-not $wire.StartsWith($cmName, [StringComparison]::Ordinal)) { throw "$($preset.Id): служебное NAME CM не совпадает с NAME сервера. Сохраните пресет в CM." }
            $newWire=$next+$wire.Substring($cmName.Length)
        }
        $text=Set-AcIniValue $doc.Text 'SERVER' 'NAME' $newWire
        if ($null -ne $cmName) { $text=Set-AcIniValue $text '__CM_SERVER' 'NAME' $next }
        [pscustomobject]@{ Preset=$preset; Before=$preset.Name; After=$next; Document=$doc; NewBytes=(ConvertTo-AcBytes $doc $text) }
    }
}

function Write-AcAtomic([string]$Path, [byte[]]$Bytes, [string]$ExpectedHash, [string]$Backup) {
    Assert-AcPlainPath $Path
    if ((Get-AcHash ([IO.File]::ReadAllBytes($Path))) -cne $ExpectedHash) { throw "Файл изменён другой программой: $Path" }
    $temp=$Path+'.simrace-'+[guid]::NewGuid().ToString('N')+'.tmp'
    try {
        [IO.File]::WriteAllBytes($temp,$Bytes)
        [IO.File]::Replace($temp,$Path,$Backup)
    } finally { if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) } }
}

function Invoke-AcRename([object[]]$Plan, [string]$Executable, [string]$CmPath) {
    Assert-AcCmClosed $CmPath
    foreach ($item in $Plan) {
        Assert-AcPreset $item.Preset
        Assert-AcStopped $item.Preset $Executable
        if ((Get-AcHash ([IO.File]::ReadAllBytes($item.Document.Path))) -ne $item.Document.Hash) { throw 'Конфигурации изменились. Обновите список.' }
    }
    $done=New-Object 'System.Collections.Generic.List[object]'
    try {
        foreach ($item in $Plan) {
            Assert-AcStopped $item.Preset $Executable
            $backup=$item.Document.Path+'.simrace-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N')+'.bak'
            Write-AcAtomic $item.Document.Path $item.NewBytes $item.Document.Hash $backup
            $done.Add([pscustomobject]@{ Item=$item; Backup=$backup })
        }
    } catch {
        $cause=$_.Exception.Message; $failures=@()
        for ($i=$done.Count-1; $i -ge 0; $i--) {
            $entry=$done[$i]
            try { Write-AcAtomic $entry.Item.Document.Path $entry.Item.Document.Bytes (Get-AcHash $entry.Item.NewBytes) ($entry.Backup+'.rollback') }
            catch { $failures += $entry.Item.Document.Path }
        }
        if ($failures.Count) { throw "$cause Не удалось откатить: $($failures -join ', '). Исходные .bak лежат рядом." }
        throw "$cause Изменения этой операции отменены; исходные .bak сохранены рядом."
    }
    $done.Count
}

function Remove-AcPreset($Preset, [string]$Executable, [string]$CmPath) {
    Assert-AcPreset $Preset
    Assert-AcCmClosed $CmPath
    Assert-AcStopped $Preset $Executable
    $archive=Join-Path ([IO.Path]::GetDirectoryName((Get-AcFullPath $Preset.Root))) '.simrace-panel-archive'
    [void][IO.Directory]::CreateDirectory($archive)
    Assert-AcPlainPath $archive
    $batch=Join-Path $archive ((Get-Date -Format 'yyyyMMdd-HHmmss')+'-'+[guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($batch)
    $destination=Join-Path $batch $Preset.Id
    $receipt=[pscustomobject]@{ Original=$Preset.Directory; Archived=$destination; Root=$Preset.Root; Name=$Preset.Name; Date=[DateTime]::UtcNow.ToString('o') }
    [IO.File]::WriteAllText((Join-Path $batch 'restore.json'),($receipt | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
    [IO.Directory]::Move($Preset.Directory,$destination)
    $receipt
}

function Restore-AcPreset($Receipt, [string]$Executable, [string]$CmPath) {
    Assert-AcCmClosed $CmPath
    $root=Get-AcFullPath $Receipt.Root; $original=Get-AcFullPath $Receipt.Original; $archived=Get-AcFullPath $Receipt.Archived
    $archive=Join-Path ([IO.Path]::GetDirectoryName($root)) '.simrace-panel-archive'
    $batch=[IO.Path]::GetDirectoryName($archived)
    if ([IO.Path]::GetDirectoryName($original) -ine $root -or [IO.Path]::GetDirectoryName($batch) -ine $archive -or [IO.Path]::GetFileName($archived) -ine [IO.Path]::GetFileName($original)) { throw 'Некорректная запись архива.' }
    if ([IO.Directory]::Exists($original) -or [IO.File]::Exists($original)) { throw 'На прежнем месте уже есть папка. Восстановление отменено.' }
    Assert-AcPlainPath $root
    Assert-AcPlainPath $archived
    $probe=[pscustomobject]@{ Config=(Join-Path $original 'server_cfg.ini'); Name=$Receipt.Name }
    Assert-AcStopped $probe $Executable
    [IO.Directory]::Move($archived,$original)
}

function Assert-AcPorts($Preset) {
    $tcp=@(Get-NetTCPConnection -State Listen -ErrorAction Stop | Select-Object -ExpandProperty LocalPort)
    $udp=@(Get-NetUDPEndpoint -ErrorAction Stop | Select-Object -ExpandProperty LocalPort)
    foreach ($key in @('Tcp','Udp','Http')) {
        $port=0
        if (-not [int]::TryParse([string]$Preset.$key,[ref]$port) -or $port -lt 1 -or $port -gt 65535) { throw "Некорректный порт $key в $($Preset.Id)." }
        $busy=if ($key -eq 'Udp') { $udp } else { $tcp }
        if ($busy -contains $port) { throw "Порт $key $port уже занят. Остановите другой сервер или измените порты в CM." }
    }
    if ($Preset.Tcp -eq $Preset.Http) { throw 'TCP_PORT и HTTP_PORT должны отличаться.' }
}

function Start-AcPreset($Preset, [string]$Executable) {
    Assert-AcPreset $Preset
    if ($Preset.Error) { throw $Preset.Error }
    Assert-AcPlainPath $Executable
    Assert-AcPlainPath $Preset.Entry
    Assert-AcStopped $Preset $Executable
    # Re-read ports as the file can have changed since the list was displayed.
    $doc=Read-AcText $Preset.Config
    if ($doc.Hash -ne $Preset.Document.Hash) { throw 'Конфигурация изменилась. Обновите список.' }
    # CM-specific wrapper/download and UDP plugin orchestration needs CM itself.
    $wrapper=Join-Path $Preset.Directory 'cm_wrapper_params.json'
    if ([IO.File]::Exists($wrapper)) {
        $params=[IO.File]::ReadAllText($wrapper) | ConvertFrom-Json
        $enabled=($null -eq $params.PSObject.Properties['enabled'] -or [bool]$params.enabled)
        if ($enabled -and (-not $params.PSObject.Properties['detailsMode'] -or [int]$params.detailsMode -ne 1)) {
            throw 'Этот пресет использует CM Server Wrapper. Запустите его через Content Manager; прямой запуск обёртки пока не поддержан.'
        }
    }
    $plugin=Get-AcIniValue $doc.Text 'SERVER' 'UDP_PLUGIN_LOCAL_PORT'
    if ($plugin -and $plugin -ne '0') { throw 'Пресет использует UDP-плагин. Запустите его через CM, чтобы поднять связанный плагин.' }
    $track=Get-AcIniValue $doc.Text 'SERVER' 'TRACK'
    $cars=Get-AcIniValue $doc.Text 'SERVER' 'CARS'
    if (-not $track -or -not $cars) { throw 'В пресете не указаны TRACK или CARS. Сохраните его в Content Manager.' }
    Assert-AcPorts $Preset
    $commandArguments='-c "'+$Preset.Config+'" -e "'+$Preset.Entry+'"'
    # A separate native console keeps the server alive after closing the panel.
    Start-Process -FilePath $Executable -ArgumentList $commandArguments -WorkingDirectory ([IO.Path]::GetDirectoryName($Executable)) -WindowStyle Minimized -PassThru -ErrorAction Stop
}

function Stop-AcPreset($Preset, [string]$Executable) {
    $state=Get-AcServerState $Preset $Executable @(Get-AcProcessSnapshot)
    if ($state.Unknown) { throw 'Конфигурация одного из процессов недоступна. Закройте его окно вручную или используйте того же пользователя Windows.' }
    foreach ($record in $state.Processes) {
        # Re-read identity immediately before stopping, then hold the process
        # handle and check its start time to avoid stopping a reused PID.
        $current=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$record.ProcessId) -OperationTimeoutSec 3 -ErrorAction Stop
        if ($null -eq $current) { continue }
        $check=Get-AcServerState $Preset $Executable @($current)
        if (-not $check.Running -or $check.Unknown -or $current.CreationDate -ne $record.CreationDate) { throw 'Процесс сервера изменился. Обновите список.' }
        $handle=Get-Process -Id $record.ProcessId -ErrorAction Stop
        try {
            [void]$handle.Handle
            if ([Math]::Abs(($handle.StartTime.ToUniversalTime()-$current.CreationDate.ToUniversalTime()).TotalSeconds) -ge 1) { throw 'PID уже принадлежит другому процессу.' }
            $handle.Kill()
            if (-not $handle.WaitForExit(3000)) { throw 'Сервер ещё завершает работу. Обновите статус.' }
        } finally { $handle.Dispose() }
    }
}
