#Requires -Version 5.1
<#
  Служба лаунчера. Работает от имени SYSTEM, запускается задачей при загрузке компьютера.
  Локальные команды проверяются временным ключом после PIN или пароля Windows.
  PIN и пароль Windows дают доступ ко всем действиям локальной панели.
  Пароль не записывается ни на диск, ни в журнал.
#>
$ErrorActionPreference = 'Stop'

$script:Root = $PSScriptRoot
$script:PipeName = 'SimraceAgent'
$script:RawUrl = 'https://raw.githubusercontent.com/velizhaninv/simrace_launcher/main'
$script:Uwfmgr = Join-Path $env:SystemRoot 'System32\uwfmgr.exe'
$script:State = 'idle'           # idle, updating, await-decision
$script:Message = ''
$script:Token = $null
$script:TokenUntil = [datetime]::MinValue
$script:UpdateProcess = $null
$script:UpdateOk = $true
$script:OverlayNext = [datetime]::MinValue
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)
$script:Listener = $null
$script:NetPort = 47615
$script:RemoteUpdate = $false
$script:RemoteRelock = $false
$script:LauncherBusy = $false
$script:LauncherSeen = [datetime]::MinValue
$script:IdleNext = [datetime]::MinValue
$script:ForceUpdate = $false
$script:WaitAction = 'update'
$script:WaitTitles = @{ update = 'Обновление'; lock = 'Блокировка'; unlock = 'Разблокировка'; reboot = 'Перезагрузка'; shutdown = 'Выключение' }
$script:LauncherReport = $null      # последний отчёт лаунчера: игра, сеанс, громкость
$script:CloseGameCmd = $null
$script:CloseGameError = ''
$script:CloseGameLastTarget = ''
$script:VolumeError = ''
$script:VolumeCmd = $null           # громкость с управляющего компьютера: лаунчер заберёт её при следующем опросе
$script:EndSessionCmd = $null       # команда для текущего сеанса, пока лаунчер не подтвердит закрытие
$script:StartSessionCmd = $null
$script:StartSessionError = ''
$script:LaunchGameCmd = $null
$script:CancelLaunchCmd = $null
$script:CancelLaunchLastId = ''
$script:CancelLaunchError = ''
$script:LaunchGameError = ''
$script:LaunchGameRequestId = ''
$script:LaunchGameRequestKey = ''
$script:RadminCmd = $null
$script:RadminError = ''
$script:RadminOpenedAt = ''
$script:MinimizeCmd = $null
$script:MinimizeError = ''
$script:PinLoaded = $false
$script:PinConfig = $null
$script:PinSyncJob = $null
$script:PinSyncNext = [datetime]::MinValue
$script:PinSyncSummary = $null
$script:SteamJob = $null
$script:SteamResult = ''
# Управляющий компьютер клуба берём из настроек (club.adminComputer). В первом клубе это SIMRACE-14, в филиале SIMRACE-1.
$script:AdminComputer = 'SIMRACE-14'
try {
    $clubAdmin = [string](Get-Content -LiteralPath (Join-Path $PSScriptRoot 'apps.json') -Raw -Encoding UTF8 | ConvertFrom-Json).club.adminComputer
    if ($clubAdmin) { $script:AdminComputer = $clubAdmin }
} catch { }
$script:AdminExtraIps = @()
try {
    $activeClub = (Get-Content (Join-Path $PSScriptRoot 'apps.json') -Raw -Encoding UTF8 | ConvertFrom-Json).club
    $activeCount = $(if ($activeClub.computers) { [int]$activeClub.computers } else { 14 })
    $profile = @((Get-Content (Join-Path $PSScriptRoot 'cockpit-networks.json') -Raw -Encoding UTF8 | ConvertFrom-Json).profiles | Where-Object { $_.adminComputer -eq $script:AdminComputer -and $_.computers -eq $activeCount }) | Select-Object -First 1
    $value = [string]$profile.addresses.($script:AdminComputer)
    $parsed = $null
    if ([Net.IPAddress]::TryParse($value,[ref]$parsed)) { $script:AdminExtraIps = @($parsed.ToString()) }
} catch { }
$script:AdminIps = @()
$script:AdminIpsUntil = [datetime]::MinValue
$script:RestartSelf = $false
function Get-LoadedAgentHash {
    # These imports are kept in the agent runspace until it restarts.
    $files = @('SimraceAgent.ps1','Maintenance.ps1','SystemManagement.ps1')
    return (@(foreach ($file in $files) {
        (Get-FileHash -LiteralPath (Join-Path $PSScriptRoot $file) -Algorithm SHA256 -ErrorAction Stop).Hash
    }) -join ':')
}
$script:AgentHash = $(try { Get-LoadedAgentHash } catch { '' })
$script:LastBusy = ''
$script:OverlayData = @{ ok = $true; enabled = $false; usedMb = 0; freeMb = 0 }

$logFolder = if (Test-Path -LiteralPath 'Z:\') { 'Z:\SIMRACE\Logs' } else { Join-Path $env:ProgramData 'SIMRACE\Logs' }
New-Item -ItemType Directory -Path $logFolder -Force | Out-Null
$script:LogFile = Join-Path $logFolder "$env:COMPUTERNAME-agent.log"

function Write-Log([string]$Text) {
    try { Add-Content -LiteralPath $script:LogFile -Value ('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Text) -Encoding UTF8 } catch { }
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Security.Principal;

public static class SimraceAgentNative
{
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool LogonUser(string user, string domain, string password, int type, int provider, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool GetTokenInformation(IntPtr token, int infoClass, IntPtr buffer, int length, out int needed);
    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);
    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")]
    private static extern uint WTSGetActiveConsoleSessionId();
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool DuplicateTokenEx(IntPtr token, uint access, IntPtr attributes, int level, int type, out IntPtr result);
    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool SetTokenInformation(IntPtr token, int infoClass, ref uint value, int length);

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct STARTUPINFO
    {
        public int cb; public string reserved; public string desktop; public string title;
        public int x; public int y; public int xSize; public int ySize; public int xChars; public int yChars;
        public int fill; public int flags; public short show; public short reserved2;
        public IntPtr reserved3; public IntPtr input; public IntPtr output; public IntPtr error;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_INFORMATION { public IntPtr process; public IntPtr thread; public int processId; public int threadId; }

    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CreateProcessAsUser(IntPtr token, string application, string commandLine, IntPtr processAttributes,
        IntPtr threadAttributes, bool inherit, uint flags, IntPtr environment, string directory, ref STARTUPINFO startup, out PROCESS_INFORMATION info);

    // Проверяет имя и пароль в Windows и входит ли учётная запись в группу администраторов.
    public static bool IsAdminPassword(string user, string password)
    {
        string domain = ".";
        int slash = user.IndexOf('\\');
        if (slash >= 0) { domain = user.Substring(0, slash); user = user.Substring(slash + 1); }
        IntPtr token;
        if (!LogonUser(user, domain, password, 2, 0, out token)) return false;   // 2 = интерактивный вход
        IntPtr buffer = IntPtr.Zero;
        try
        {
            int needed;
            GetTokenInformation(token, 2, IntPtr.Zero, 0, out needed);           // 2 = TokenGroups
            buffer = Marshal.AllocHGlobal(needed);
            if (!GetTokenInformation(token, 2, buffer, needed, out needed)) return false;
            int count = Marshal.ReadInt32(buffer);
            IntPtr item = IntPtr.Add(buffer, IntPtr.Size);
            for (int i = 0; i < count; i++)
            {
                IntPtr sid = Marshal.ReadIntPtr(item);
                if (new SecurityIdentifier(sid).Value == "S-1-5-32-544") return true;
                item = IntPtr.Add(item, IntPtr.Size * 2);
            }
            return false;
        }
        finally
        {
            if (buffer != IntPtr.Zero) Marshal.FreeHGlobal(buffer);
            CloseHandle(token);
        }
    }

    // Открывает окно на экране текущего пользователя с правами службы. Возвращает 0 или код ошибки Windows.
    public static int StartOnConsole(string commandLine, string directory)
    {
        const uint ALL_ACCESS = 0xF01FF;
        IntPtr own, duplicate = IntPtr.Zero;
        if (!OpenProcessToken(GetCurrentProcess(), ALL_ACCESS, out own)) return Marshal.GetLastWin32Error();
        try
        {
            if (!DuplicateTokenEx(own, ALL_ACCESS, IntPtr.Zero, 2, 1, out duplicate)) return Marshal.GetLastWin32Error();
            uint session = WTSGetActiveConsoleSessionId();
            if (!SetTokenInformation(duplicate, 12, ref session, 4)) return Marshal.GetLastWin32Error();   // 12 = TokenSessionId
            STARTUPINFO startup = new STARTUPINFO();
            startup.cb = Marshal.SizeOf(typeof(STARTUPINFO));
            startup.desktop = "winsta0\\default";
            PROCESS_INFORMATION info;
            if (!CreateProcessAsUser(duplicate, null, commandLine, IntPtr.Zero, IntPtr.Zero, false, 0, IntPtr.Zero, directory, ref startup, out info))
                return Marshal.GetLastWin32Error();
            CloseHandle(info.thread);
            CloseHandle(info.process);
            return 0;
        }
        finally
        {
            if (duplicate != IntPtr.Zero) CloseHandle(duplicate);
            CloseHandle(own);
        }
    }
}
'@

# ---------- Запись о начатом обновлении: должна пережить перезагрузку ----------

# На диске Z: она сохраняется сама. На защищённом C: файл фиксируется командой uwfmgr, поэтому создаём его заранее.
function Get-StateFile {
    $folder = if (Test-Path -LiteralPath 'Z:\') { 'Z:\SIMRACE-Agent' } else { Join-Path $env:ProgramData 'SIMRACE\Agent' }
    if (-not (Test-Path -LiteralPath $folder)) {
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        & icacls.exe $folder /inheritance:r /grant '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' /Q | Out-Null
    }
    $file = Join-Path $folder 'pending.txt'
    if (-not (Test-Path -LiteralPath $file)) { Set-Content -LiteralPath $file -Value '' -Encoding ASCII }
    return $file
}

function Set-Pending([string]$Value, [switch]$RequireCommit) {
    $file = Get-StateFile
    Set-Content -LiteralPath $file -Value $Value -Encoding ASCII
    if ($file -like 'C:*' -or $file -like "$env:SystemDrive*") {
        & $script:Uwfmgr file commit $file | Out-Null
        if ($RequireCommit -and $LASTEXITCODE -ne 0) { throw 'Не удалось сохранить этап обслуживания для перезагрузки.' }
    }
}

function Get-Pending {
    return ([string](Get-Content -LiteralPath (Get-StateFile) -Raw -ErrorAction SilentlyContinue)).Trim()
}

# ---------- UWF и перезагрузка ----------

function Get-UwfFilter { return (Get-CimInstance -Namespace 'root\standardcimv2\embedded' -ClassName UWF_Filter -OperationTimeoutSec 3 -ErrorAction SilentlyContinue) }

# ---------- Файл подкачки на диске Z: ----------

$script:PageDrive = 'Z:'
$script:PageFileMB = 15000
$script:MemoryKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'

# Защищён ли диск после следующей загрузки
function Test-NextProtected([string]$Letter) {
    return [bool](Get-CimInstance -Namespace 'root\standardcimv2\embedded' -ClassName UWF_Volume -OperationTimeoutSec 3 -ErrorAction SilentlyContinue |
        Where-Object { -not $_.CurrentSession -and $_.DriveLetter -eq $Letter -and $_.Protected })
}

# Файл подкачки фиксированного размера на Z:, сам диск Z: без защиты UWF.
# Вызывается при каждой загрузке и перед включением защиты. Если всё уже настроено, ничего не меняет.
# Новый файл подкачки начинает работать после следующей перезагрузки.
function Set-PageFileOnZ {
    if (-not (Test-Path -LiteralPath "$($script:PageDrive)\")) {
        Write-Log "Диска $($script:PageDrive) нет, файл подкачки не настроен"
        return
    }
    $wanted = "$($script:PageDrive)\pagefile.sys $($script:PageFileMB) $($script:PageFileMB)"
    $current = @((Get-ItemProperty -Path $script:MemoryKey -Name PagingFiles -ErrorAction SilentlyContinue).PagingFiles | Where-Object { $_ })
    if ($current.Count -eq 1 -and $current[0] -eq $wanted) { return }
    # Как в UWF-Panel: пишем только пока защита в текущей сессии выключена, иначе запись уйдёт в оверлей
    $filter = Get-UwfFilter
    if ($filter -and $filter.CurrentEnabled) {
        Write-Log "Файл подкачки в реестре: $($current -join '; '). Защита включена, исправится при обслуживании с выключенной защитой"
        return
    }
    # Явная запись размера заодно выключает «Автоматически выбирать объём файла подкачки»
    Set-ItemProperty -Path $script:MemoryKey -Name PagingFiles -Type MultiString -Value @($wanted)
    Write-Log "Файл подкачки прописан: $wanted (было: $($current -join '; ')). Заработает после перезагрузки"
}

# ---------- Размер overlay ----------

$script:OverlayMB = 12288      # 12 ГБ

# Overlay UWF на диске: 12 ГБ, пороги как в UWF-Panel (предупреждение 2/3, критический 90%).
# Размер меняется со следующей загрузки. Меняем только при выключенной защите: тогда свободное место на C: известно точно.
function Set-OverlaySize {
    $filter = Get-UwfFilter
    if (-not $filter -or $filter.CurrentEnabled) { return }
    $next = Get-CimInstance -Namespace 'root\standardcimv2\embedded' -ClassName UWF_OverlayConfig -ErrorAction SilentlyContinue |
        Where-Object { -not $_.CurrentSession } | Select-Object -First 1
    if (-not $next -or [int]$next.MaximumSize -eq $script:OverlayMB) { return }
    if ($next.Type -eq 0) {
        # Overlay в ОЗУ: 12 ГБ памяти под него не отдаём, раньше это приводило к перезагрузкам
        Write-Log "Overlay в оперативной памяти, $($next.MaximumSize) МБ: размер не меняю. Переведи overlay на диск в панели UWF"
        return
    }
    $volume = Get-Volume -DriveLetter $env:SystemDrive.TrimEnd(':') -ErrorAction SilentlyContinue
    $limitMb = $(if ($volume) { ([math]::Floor($volume.SizeRemaining / 1GB) - 2) * 1024 } else { 0 })
    if ($limitMb -lt $script:OverlayMB) {
        Write-Log "Overlay 12 ГБ не помещается на $($env:SystemDrive): можно $limitMb МБ. Оставлено $($next.MaximumSize) МБ"
        return
    }
    $mb = $script:OverlayMB
    & $script:Uwfmgr overlay set-size $mb | Out-Null
    & $script:Uwfmgr overlay set-warningthreshold ([math]::Round($mb * 2 / 3)) | Out-Null
    & $script:Uwfmgr overlay set-criticalthreshold ([math]::Round($mb * 0.9)) | Out-Null
    $check = Get-CimInstance -Namespace 'root\standardcimv2\embedded' -ClassName UWF_OverlayConfig -ErrorAction SilentlyContinue |
        Where-Object { -not $_.CurrentSession } | Select-Object -First 1
    Write-Log "Overlay после перезагрузки: $($check.MaximumSize) МБ (было $($next.MaximumSize) МБ)"
}

# Включение и выключение защиты: те же шаги и проверки, что в UWF-Panel
function Set-Uwf([bool]$Enable) {
    $filter = Get-UwfFilter
    if (-not $filter) { throw 'UWF на этом компьютере нет.' }
    $page = "$($script:PageDrive)\"
    if ($Enable) {
        # 1. Диск подкачки без защиты
        if ((Test-Path -LiteralPath $page) -and (Test-NextProtected $script:PageDrive)) { & $script:Uwfmgr volume unprotect $script:PageDrive | Out-Null }
        # 2. Системный диск под защиту
        if (-not (Test-NextProtected $env:SystemDrive)) { & $script:Uwfmgr volume protect $env:SystemDrive | Out-Null }
        # 3. Включить фильтр со следующей загрузки
        & $script:Uwfmgr filter enable | Out-Null
        # Overlay 12 ГБ. Ошибка размера не мешает включить защиту.
        try { Set-OverlaySize } catch { Write-Log "Ошибка настройки overlay: $_" }
        # 4. Заново прописать подкачку, только пока защита в текущей сессии выключена: иначе запись уйдёт в оверлей
        if (-not $filter.CurrentEnabled -and (Test-Path -LiteralPath $page)) {
            Set-ItemProperty -Path $script:MemoryKey -Name PagingFiles -Type MultiString -Value @("$($script:PageDrive)\pagefile.sys $($script:PageFileMB) $($script:PageFileMB)")
        }
        # Проверка результата
        $ok = (Get-UwfFilter).NextEnabled -and (Test-NextProtected $env:SystemDrive)
        if (Test-Path -LiteralPath $page) { $ok = $ok -and -not (Test-NextProtected $script:PageDrive) }
        if (-not $ok) { throw 'Не удалось включить защиту: проверь UWF на этом компьютере.' }
    }
    else {
        & $script:Uwfmgr filter disable | Out-Null
        if ((Get-UwfFilter).NextEnabled) { throw 'Не удалось выключить защиту.' }
    }
    Write-Log "UWF после перезагрузки: $(if ($Enable) { 'включён' } else { 'выключен' })"
}

function Restart-Pc {
    Write-Log 'Перезагрузка'
    [void](Start-Process -FilePath 'shutdown.exe' -ArgumentList '/r /t 3 /f' -WindowStyle Hidden)
}

# ---------- Обновление ----------

function Start-Update {
    if ($script:State -eq 'updating') { return }
    $script:State = 'updating'
    $script:Message = ''
    Write-Log 'Обновление запущено'
    $arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $script:Root 'Update-Apply.ps1')`""
    $script:UpdateProcess = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $arguments -WindowStyle Hidden -PassThru
    $null = $script:UpdateProcess.Handle      # без этого ExitCode будет пустым
}

# Шкала оверлея: значения обновляются здесь раз в 10 секунд, а лаунчер получает готовый ответ без задержки
# Медленные WMI/CIM-запросы выполняются отдельно от TCP и локального канала.
# Одновременно допускается только один сборщик. Зависший провайдер не блокирует службу.
function Update-OverlayCache {
    if ($script:TelemetryJob) {
        if (-not $script:TelemetryJob.Async.IsCompleted) { return }
        $job = $script:TelemetryJob
        $script:TelemetryJob = $null
        try {
            $result = @($job.Ps.EndInvoke($job.Async)) | Select-Object -Last 1
            if ($result) {
                if ($null -ne $result.Volumes) { $script:ControlVolumes = @($result.Volumes) }
                if ($result.Filter) { $script:StatusFilter = $result.Filter }
                if ($result.OverlayOk) { $script:OverlayData = $result.Overlay }
                if ($result.PagesOk) { $script:OverlayData.pages = @($result.Pages) }
                if ($result.MacsOk) { $script:WakeMacs = @($result.Macs); $script:WakeMacsUntil = (Get-Date).AddMinutes(10) }
                if ($result.LanIpsOk) {
                    $script:LanIps = @($result.LanIps)
                    $script:LanIpsKnown = $true
                }
                else { $script:LanIps = @(); $script:LanIpsKnown = $false }
                $script:TelemetryAt = Get-Date
            }
        }
        catch { Write-Log "Телеметрия не обновлена: $($_.Exception.Message)" }
        finally { $job.Ps.Dispose() }
        $script:OverlayNext = (Get-Date).AddSeconds(10)
    }
    if ((Get-Date) -lt $script:OverlayNext) { return }
    $worker = [powershell]::Create()
    [void]$worker.AddScript("function Get-ControlVolumes { ${function:Get-ControlVolumes} }")
    [void]$worker.AddScript({
        function Select-LanIPv4($Adapters, $Configurations) {
            $connected = @($Adapters | Where-Object { $_.PhysicalAdapter -eq $true -and $_.NetConnectionStatus -eq 2 } | ForEach-Object { $_.Index })
            return @(foreach ($config in $Configurations) {
                if (-not $config.IPEnabled -or $connected -notcontains $config.Index) { continue }
                foreach ($address in @($config.IPAddress)) {
                    $ip = $null
                    if ([string]$address -match '^192\.168\.\d{1,3}\.\d{1,3}$' -and [Net.IPAddress]::TryParse([string]$address,[ref]$ip) -and $ip.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork) { $ip.ToString() }
                }
            }) | Sort-Object -Unique
        }
        $r = @{ Filter = $null; OverlayOk = $false; PagesOk = $false; MacsOk = $false; LanIpsOk = $false; LanIps = @() }
        try {
            $f = Get-CimInstance -Namespace 'root\standardcimv2\embedded' -ClassName UWF_Filter -OperationTimeoutSec 3 -ErrorAction Stop
            if ($f) { $r.Filter = [pscustomobject]@{ CurrentEnabled = [bool]$f.CurrentEnabled; NextEnabled = [bool]$f.NextEnabled } }
        } catch { }
        try {
            $o = Get-CimInstance -Namespace 'root\standardcimv2\embedded' -ClassName UWF_Overlay -OperationTimeoutSec 3 -ErrorAction Stop | Select-Object -First 1
            if ($o) { $r.Overlay = @{ ok = $true; enabled = [bool]$r.Filter.CurrentEnabled; usedMb = [double]$o.OverlayConsumption; freeMb = [double]$o.AvailableSpace }; $r.OverlayOk = $true }
        } catch { }
        try { $r.Pages = @(Get-CimInstance Win32_PageFileUsage -OperationTimeoutSec 3 -ErrorAction Stop | ForEach-Object { "$($_.Name)|$($_.AllocatedBaseSize)" }); $r.PagesOk = $true } catch { }
        try {
            $adapters = @(Get-CimInstance Win32_NetworkAdapter -Filter 'PhysicalAdapter = True' -OperationTimeoutSec 3 -ErrorAction Stop)
            $r.Macs = @($adapters | Where-Object { $_.AdapterTypeID -eq 0 -and $_.MACAddress } | ForEach-Object { $_.MACAddress })
            $r.MacsOk = $true
            $configurations = @(Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled = True' -OperationTimeoutSec 3 -ErrorAction Stop)
            $r.LanIps = @(Select-LanIPv4 $adapters $configurations)
            $r.LanIpsOk = $true
        } catch { }
        $r.Volumes = @(Get-ControlVolumes)
        return $r
    })
    try { $script:TelemetryJob = @{ Ps = $worker; Async = $worker.BeginInvoke() } }
    catch { $worker.Dispose(); $script:OverlayNext = (Get-Date).AddSeconds(10); Write-Log 'Не запущен фоновый сбор телеметрии' }
}

# Вызывается раз в секунду, пока никто не подключён
function Update-AgentState {
    if ($script:CloseGameCmd -and [datetime]::UtcNow.Ticks -ge [long]$script:CloseGameCmd.expires) {
        $script:CloseGameCmd = $null
        $script:CloseGameError = 'Лаунчер не подтвердил закрытие игры.'
    }
    if ($script:RestartSelf) {
        # Ответ на последнюю команду уже отправлен: выходим, через полминуты задание запустит новую версию
        try { if ($script:Listener) { $script:Listener.Stop() } } catch { }
        [Environment]::Exit(0)
    }
    if ($script:SystemManagementAvailable) { Update-SystemManagement }
    Update-OverlayCache
    if ($script:PinConfig) { Update-PinSync }
    Update-Network
    if ($script:EndSessionCmd -and [datetime]::UtcNow.Ticks -ge [long]$script:EndSessionCmd.expires) {
        Complete-EndSession 'Лаунчер не подтвердил завершение сеанса.'
    }
    if ($script:MinimizeCmd -and [datetime]::UtcNow.Ticks -ge [long]$script:MinimizeCmd.expires) {
        $script:MinimizeCmd = $null
        $script:MinimizeError = 'Лаунчер не подтвердил изменение состояния окна.'
        Write-Log $script:MinimizeError
    }
    if ($script:StartSessionCmd -and [datetime]::UtcNow.Ticks -ge [long]$script:StartSessionCmd.expires) {
        $script:StartSessionCmd = $null
        $script:StartSessionError = 'Лаунчер не подтвердил начало сеанса.'
        Write-Log $script:StartSessionError
    }
    if ($script:LaunchGameCmd -and [datetime]::UtcNow.Ticks -ge [long]$script:LaunchGameCmd.expires) {
        $script:LaunchGameCmd = $null
        $script:LaunchGameError = 'Лаунчер не подтвердил запуск игры.'
    }
    if ($script:RadminCmd -and [datetime]::UtcNow.Ticks -ge [long]$script:RadminCmd.expires) {
        $script:RadminCmd = $null
        $script:RadminError = 'Лаунчер не подтвердил открытие Radmin VPN.'
    }
    if ($script:CancelLaunchCmd -and [datetime]::UtcNow.Ticks -ge [long]$script:CancelLaunchCmd.expires) {
        $script:CancelLaunchCmd = $null
        $script:CancelLaunchError = 'Лаунчер не подтвердил отмену запуска.'
    }
    Update-WaitingUpdate
    if ($script:SteamJob) { Update-SteamMaintenance }
    if ($script:State -ne 'updating' -or -not $script:UpdateProcess -or -not $script:UpdateProcess.HasExited) { return }
    $code = $script:UpdateProcess.ExitCode
    $script:UpdateProcess = $null
    $result = Join-Path $env:ProgramData 'SIMRACE\update-result.txt'
    $text = ''
    $script:UpdateOk = $code -eq 0
    if (Test-Path -LiteralPath $result) { $text = ([string](Get-Content -LiteralPath $result -Raw -Encoding UTF8)).Trim() }
    if ($code -eq 0) { $script:Message = "Лаунчер обновлён. $text".Trim() }
    else { $script:Message = "Обновить не удалось. Прежняя версия осталась. $text".Trim() }
    Write-Log "Обновление завершено, код $code. $text"
    if ($script:RemoteUpdate) {
        # Обновление с администраторского компьютера: без вопросов возвращаем защиту, как была
        $script:RemoteUpdate = $false
        if ($script:RemoteRelock) {
            $script:RemoteRelock = $false
            try {
                Set-Uwf $true
                $script:State = 'rebooting'
                Restart-Pc
                return
            }
            catch {
                $script:UpdateOk = $false
                $script:Message = "Защита не включилась после обновления: $($_.Exception.Message)"
                Write-Log $script:Message
            }
        }
        Request-LauncherRestart
        $script:State = 'idle'
        Restart-AgentIfChanged
        return
    }
    $script:State = 'await-decision'
}

# ---------- Обновление по команде с администраторского компьютера ----------

# После обновления без перезагрузки на диске уже новая служба, а работает старая.
# Разовое задание запускает новую через 30 секунд, а эта служба завершается.
function Restart-AgentIfChanged {
    try {
        if ((Get-LoadedAgentHash) -eq $script:AgentHash) { return }
        $action = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\schtasks.exe') -Argument '/Run /TN "\SIMRACE\SIMRACE Agent"'
        $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddSeconds(30)
        $trigger.EndBoundary = (Get-Date).AddMinutes(10).ToString('s')
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -DeleteExpiredTaskAfter (New-TimeSpan -Minutes 5)
        $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
        Register-ScheduledTask -TaskName 'SIMRACE Agent Restart' -TaskPath '\SIMRACE\' -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
        Write-Log 'Служба обновилась: перезапускаю, чтобы заработала новая версия'
        $script:RestartSelf = $true
    }
    catch { Write-Log "Новая версия службы заработает после перезагрузки: $_" }
}

# Лаунчер сам перезапустится, когда закончится сеанс
function Request-LauncherRestart {
    try { Set-Content -LiteralPath (Join-Path $script:Root 'restart-request.txt') -Value (Get-Date -Format o) -Encoding ASCII }
    catch { Write-Log "Запрос перезапуска лаунчера не записан: $_" }
}

# Чем занят кокпит. Пустая строка: свободен.
# Ограничитель один: сеанс в лаунчере. Сеанс завершён — можно обновлять.
function Get-BusyReason {
    if ($script:SochiWorker) { return 'Установка трассы AC' }
    if ($script:controlPending -or ($script:LauncherReport.maintenance.state -eq 'running' -and ((Get-Date)-$script:LauncherSeen).TotalSeconds -lt 15)) { if ((Get-ControlPending) -or $script:LauncherReport.maintenance.state -eq 'running') {return 'Обслуживание Control'} }
    if ($script:SystemManagementAvailable -and (Test-SystemBusy)) { return 'выполняется системная операция' }
    if ($script:CloseGameCmd) { return 'закрывается игра' }
    if ($script:CancelLaunchCmd) { return 'отменяется запуск игры' }
    if ($script:LaunchGameCmd) { return 'запускается игра' }
    if ($script:StartSessionCmd) { return 'начинается сеанс' }
    if ($script:EndSessionCmd) { return 'завершается сеанс' }
    if ($script:LauncherBusy) { return $(if (((Get-Date) - $script:LauncherSeen).TotalSeconds -lt 15) { 'идёт сеанс' } else { 'нет свежего подтверждения завершения сеанса' }) }
    return ''
}

function Complete-EndSession([string]$ErrorMessage) {
    $script:EndSessionCmd = $null
    if ($ErrorMessage) {
        $script:UpdateOk = $false
        $script:Message = $ErrorMessage
        if ($script:State -eq 'waiting-idle') {
            $script:State = 'idle'
            $script:ForceUpdate = $false
            $script:Message += ' Команда из очереди отменена.'
        }
        Write-Log $script:Message
        return
    }
    $script:IdleNext = [datetime]::MinValue
    Write-Log 'Лаунчер подтвердил завершение сеанса'
}

function Update-WaitingUpdate {
    if ($script:EndSessionCmd -or $script:State -ne 'waiting-idle' -or (Get-Date) -lt $script:IdleNext) { return }
    $script:IdleNext = (Get-Date).AddSeconds(30)
    $busy = $(if ($script:ForceUpdate) { '' } else { Get-BusyReason })
    $title = $script:WaitTitles[$script:WaitAction]
    if ($busy) {
        # Причину ожидания пишем в журнал один раз, при её смене
        if ($busy -ne $script:LastBusy) { Write-Log "$title по сети ждёт: $busy" }
        $script:LastBusy = $busy
        return
    }
    $script:ForceUpdate = $false
    Write-Log "$title по сети: кокпит свободен, начинаю"
    if ($script:WaitAction -eq 'reboot') {
        $script:State = 'rebooting'
        Restart-Pc
        return
    }
    if ($script:WaitAction -eq 'shutdown') {
        $script:State = 'shutdown'
        Write-Log 'Выключение'
        [void](Start-Process -FilePath 'shutdown.exe' -ArgumentList '/s /t 3 /f' -WindowStyle Hidden)
        return
    }
    if ($script:WaitAction -eq 'unlock') {
        try {
            $filter = Get-UwfFilter
            Set-Uwf $false
            if (-not $filter.CurrentEnabled) {
                # Защита уже выключена: перезагрузка не нужна
                $script:State = 'idle'
                Write-Log 'Разблокировка по сети: защита уже выключена'
                return
            }
            $script:State = 'rebooting'
            Restart-Pc
        }
        catch {
            $script:State = 'idle'
            $script:UpdateOk = $false
            $script:Message = "Разблокировка по сети не выполнена: $($_.Exception.Message)"
            Write-Log $script:Message
        }
        return
    }
    if ($script:WaitAction -eq 'lock') {
        try {
            $filter = Get-UwfFilter
            Set-Uwf $true
            if ($filter.CurrentEnabled) {
                # Защита уже работает: перезагрузка не нужна
                $script:State = 'idle'
                Write-Log 'Блокировка по сети: защита уже включена'
                return
            }
            $script:State = 'rebooting'
            Restart-Pc
        }
        catch {
            $script:State = 'idle'
            $script:UpdateOk = $false
            $script:Message = "Блокировка по сети не выполнена: $($_.Exception.Message)"
            Write-Log $script:Message
        }
        return
    }
    $filter = Get-UwfFilter
    if ($filter -and $filter.CurrentEnabled) {
        Set-Pending 'remote-relock'
        try { Set-Uwf $false }
        catch {
            Set-Pending ''
            $script:State = 'idle'
            $script:UpdateOk = $false
            $script:Message = "Обновление по сети не выполнено: $($_.Exception.Message)"
            Write-Log $script:Message
            return
        }
        $script:State = 'rebooting'
        Restart-Pc
        return
    }
    $script:RemoteUpdate = $true
    $script:RemoteRelock = $false
    $script:State = 'idle'
    Start-Update
}

function Read-AgentLine($Stream, [int]$MaxBytes = 65536, [int]$TimeoutMs = 3000) {
    $buffer = New-Object byte[] 4096
    $bytes = [IO.MemoryStream]::new()
    $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
    try {
        while ($true) {
            $read = $Stream.ReadAsync($buffer,0,$buffer.Length)
            $left = [int][math]::Max(0,($deadline - (Get-Date)).TotalMilliseconds)
            if (-not $read.Wait($left)) { throw 'Истекло время чтения команды.' }
            $count = $read.Result
            if (-not $count) { return [Text.Encoding]::UTF8.GetString($bytes.ToArray()).TrimEnd([char]13) }
            $end = [Array]::IndexOf($buffer,[byte]10,0,$count)
            $take = $(if ($end -ge 0) { $end } else { $count })
            if ($bytes.Length + $take -gt $MaxBytes) { throw 'Слишком большая команда.' }
            $bytes.Write($buffer,0,$take)
            if ($end -ge 0) { return [Text.Encoding]::UTF8.GetString($bytes.ToArray()).TrimEnd([char]13) }
        }
    }
    finally { $bytes.Dispose() }
}

function Update-Network {
    if ($script:SochiWorker -and $script:SochiWorker.job.IsCompleted) {
        $task = $script:SochiWorker
        try { Write-Log ("Sochi 2021: " + ($task.ps.EndInvoke($task.job) -join ' ')) }
        catch { Write-Log "Sochi 2021: $_" }
        finally { $task.ps.Dispose(); $script:SochiWorker = $null }
    }
    if (-not $script:Listener) { return }
    $budget = [Diagnostics.Stopwatch]::StartNew(); $handled = 0
    while ($handled -lt 16 -and $budget.ElapsedMilliseconds -lt 2000 -and $script:Listener.Pending()) {
        $handled++
        $client = $script:Listener.AcceptTcpClient()
        try {
            $client.ReceiveTimeout = 3000
            $client.SendTimeout = 3000
            $stream = $client.GetStream()
            $reader = New-Object System.IO.StreamReader($stream, $script:Utf8, $false, 4096, $true)
            $writer = New-Object System.IO.StreamWriter($stream, $script:Utf8, 4096, $true)
            $writer.AutoFlush = $true
            $line = Read-AgentLine $stream 8192 3000
            $response = $null
            $remote = $client.Client.RemoteEndPoint.Address
            $request = $line | ConvertFrom-Json
            if ($request.action -ceq 'sochi-2021') {
                if ($request.target -cne $env:COMPUTERNAME -or $request.check -isnot [bool] -or $script:AdminComputer -ne 'SIMRACE-14' -or
                    $remote.MapToIPv4().ToString() -notlike '192.168.1.*' -or !(Test-AdminSource $remote)) { $writer.WriteLine('error access'); continue }
                $session = Get-SessionReport
                if (!$session -or $session.active -or $session.game -or (Get-BusyReason) -or $script:SteamJob -or $script:State -ne 'idle' -or (Get-Pending)) {
                    $writer.WriteLine('error busy'); continue
                }
                if (!$request.check -and (!$script:StatusFilter -or $script:StatusFilter.CurrentEnabled -or $script:StatusFilter.NextEnabled)) {
                    $writer.WriteLine('error UWF'); continue
                }
                $worker = [powershell]::Create()
                try {
                    [void]$worker.AddScript({
                        param($module,$peer,$check)
                        $ErrorActionPreference='Stop'
                        try { . $module; Receive-Sochi $peer $check } finally { $peer.Close() }
                    }).AddArgument("$PSScriptRoot\TrackSochi.ps1").AddArgument($client).AddArgument($request.check)
                    $script:SochiWorker = @{ ps=$worker; job=$worker.BeginInvoke() }
                    $client = $null
                } catch { $worker.Dispose(); throw }
                continue
            }
            try { $response = Invoke-NetRequest $request $remote }
            catch { $response = @{ ok = $false; error = $_.Exception.Message } }
            $writer.WriteLine(($response | ConvertTo-Json -Compress -Depth 8))
        }
        catch { Write-Log "Ошибка сетевой команды: $_" }
        finally { if ($client) { $client.Close() } }
    }
}

# Блокировку и перезагрузку принимаем только с управляющего компьютера клуба ($script:AdminComputer).
# У него может быть несколько адресов (локальная сеть, Radmin VPN), поэтому проверяем двумя способами:
# адреса по имени управляющего компьютера и имя компьютера по адресу, с которого пришла команда.
# Что сейчас на кокпите по словам лаунчера: игра, начало сеанса, длительность, громкость
function Get-ReportPercent($Value) {
    if ($null -eq $Value -or $Value -is [bool]) { return $null }
    $number = 0.0
    if (-not [double]::TryParse([string]$Value, [Globalization.NumberStyles]::Float, [cultureinfo]::InvariantCulture, [ref]$number) -or [double]::IsNaN($number) -or [double]::IsInfinity($number)) { return $null }
    return [int][math]::Round([math]::Max(0,[math]::Min(100,$number)))
}

function Get-SessionReport {
    $report = $script:LauncherReport
    if (-not $report -or ((Get-Date) - $script:LauncherSeen).TotalSeconds -ge 15) { return $null }
    $elapsed = [double]$report.elapsed
    # Отчёт приходит раз в 2 секунды: добавляем время с его прихода, если сеанс не на паузе
    if ($report.session -and -not $report.paused) { $elapsed += ((Get-Date) - $script:LauncherSeen).TotalSeconds }
    return @{
        active = [bool]$report.session; paused = [bool]$report.paused; game = [string]$report.game
        start = [string]$report.start; elapsed = [int]$elapsed
        system = Get-ReportPercent $report.volSystem; gameVolume = Get-ReportPercent $report.volGame; mumble = Get-ReportPercent $report.volMumble
        net = [string]$report.net; internet = $report.internet; vpn = [string]$report.vpn; base = $report.base
    }
}

# ---------- Статистика ----------
# Файл на незащищённом диске Z: записи переживают перезагрузку при включённой защите
function Get-StatFile {
    $root = $(if (Test-Path -LiteralPath 'Z:\') { 'Z:\SIMRACE\Stats' } else { Join-Path $env:ProgramData 'SIMRACE\Stats' })
    if (-not (Test-Path -LiteralPath $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null }
    return (Join-Path $root 'sessions.jsonl')
}

function Add-StatLine([string]$Line) {
    try { Add-Content -LiteralPath (Get-StatFile) -Value $Line -Encoding UTF8 -ErrorAction Stop }
    catch {
        Write-Log "Статистика не записана: $_"
        throw
    }
}

function Get-StatLines([int]$Days) {
    $file = Get-StatFile
    if (-not (Test-Path -LiteralPath $file)) { return @() }
    $since = (Get-Date).Date.AddDays(-$Days)
    $result = New-Object System.Collections.ArrayList
    foreach ($line in [System.IO.File]::ReadAllLines($file)) {
        if (-not $line) { continue }
        try {
            $item = $line | ConvertFrom-Json
            if ([datetime]$item.start -ge $since) { [void]$result.Add($item) }
        }
        catch { }
    }
    return $result.ToArray()
}

# ---------- Включение по сети ----------
# MAC-адреса проводных сетевых карт: по ним SIMRACE-14 будит выключенный кокпит
$script:LanIps = @()
$script:LanIpsKnown = $false
$script:WakeMacs = @()
$script:WakeMacsUntil = [datetime]::MinValue
function Get-WakeMacs {
    if ((Get-Date) -lt $script:WakeMacsUntil) { return $script:WakeMacs }
    $script:WakeMacsUntil = (Get-Date).AddMinutes(10)
    try {
        $script:WakeMacs = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.MediaType -eq '802.3' -and $_.MacAddress } | ForEach-Object { $_.MacAddress })
    }
    catch { $script:WakeMacs = @() }
    return $script:WakeMacs
}

# Windows-часть Wake-on-LAN: пробуждение сетевой карты по «магическому пакету» и выключенный быстрый запуск.
# Пишем только при выключенной защите, иначе изменения пропадут. BIOS настраивается вручную.
function Set-WakeOnLan {
    $filter = Get-UwfFilter
    if ($filter -and $filter.CurrentEnabled) { return }
    foreach ($adapter in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.MediaType -eq '802.3' })) {
        try {
            $power = Get-NetAdapterPowerManagement -Name $adapter.Name -ErrorAction Stop
            if ([string]$power.WakeOnMagicPacket -ne 'Enabled') {
                Set-NetAdapterPowerManagement -Name $adapter.Name -WakeOnMagicPacket Enabled -NoRestart -ErrorAction Stop
                Write-Log "Wake-on-LAN включён в Windows: $($adapter.Name)"
            }
        }
        catch { Write-Log "Wake-on-LAN не включён на $($adapter.Name): $_" }
        $property = Get-NetAdapterAdvancedProperty -Name $adapter.Name -RegistryKeyword '*WakeOnMagicPacket' -ErrorAction SilentlyContinue
        if ($property -and [string]$property.RegistryValue -ne '1') {
            try { Set-NetAdapterAdvancedProperty -Name $adapter.Name -RegistryKeyword '*WakeOnMagicPacket' -RegistryValue 1 -NoRestart -ErrorAction Stop } catch { }
        }
    }
    # Быстрый запуск мешает пробуждению из выключенного состояния
    $powerKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'
    if ((Get-ItemProperty -Path $powerKey -Name HiberbootEnabled -ErrorAction SilentlyContinue).HiberbootEnabled -ne 0) {
        Set-ItemProperty -Path $powerKey -Name HiberbootEnabled -Type DWord -Value 0
        Write-Log 'Быстрый запуск Windows выключен: нужен для включения по сети'
    }
}

# ---------- Обновления игр в Steam ----------
# У каждой установленной игры ставим «Обновлять игру только при её запуске» (AutoUpdateBehavior = 1),
# чтобы Steam не качал обновления в фоне и не заполнял overlay при включённой защите.
# Пишем только при выключенной защите и закрытом Steam: иначе изменения пропадут или Steam их перезапишет.
function Get-SteamInstallRoots {
    $roots = @()
    foreach ($key in 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam') {
        $value = (Get-ItemProperty -Path $key -ErrorAction SilentlyContinue).InstallPath
        if ($value) { $roots += $value }
    }
    $roots | Sort-Object -Unique
}

function Get-SteamManifests {
    $libraries = @()
    foreach ($root in (Get-SteamInstallRoots)) {
        $libraries += $root
        $vdf = Join-Path $root 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf) {
            foreach ($match in [regex]::Matches((Get-Content -LiteralPath $vdf -Raw -Encoding UTF8), '"path"\s+"([^"]+)"')) { $libraries += ($match.Groups[1].Value -replace '\\\\', '\') }
        }
    }
    foreach ($library in @($libraries | Sort-Object -Unique)) {
        $apps = Join-Path $library 'steamapps'
        if (-not (Test-Path -LiteralPath $apps)) { continue }
        Get-ChildItem -LiteralPath $apps -Filter 'appmanifest_*.acf' -File
    }
}

function Set-SteamManifestBehavior($File, [int]$Behavior) {
    $text = [System.IO.File]::ReadAllText($File.FullName, $script:Utf8)
    $pattern = '("AutoUpdateBehavior"\s+")\d+(")'
    if ($text -notmatch $pattern) {
        if ($Behavior -eq 2) { throw "В $($File.Name) нет настройки обновлений." }
        return $false
    }
    $updated = [regex]::Replace($text, $pattern, ('${1}' + $Behavior + '${2}'), 'IgnoreCase')
    if ($updated -ceq $text) { return $false }
    $temp = "$($File.FullName).$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [System.IO.File]::WriteAllText($temp, $updated, $script:Utf8)
        [System.IO.File]::Replace($temp, $File.FullName, [NullString]::Value)
    }
    finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -ErrorAction SilentlyContinue } }
    return $true
}

function Set-SteamUpdateOnLaunch {
    $filter = Get-UwfFilter
    if (($filter -and $filter.CurrentEnabled) -or (Get-Process -Name steam -ErrorAction SilentlyContinue)) { return }
    $files = @(Get-SteamManifests)
    $changed = 0
    foreach ($file in $files) {
        try { if (Set-SteamManifestBehavior $file 1) { $changed++ } }
        catch { Write-Log "Обновления Steam: не изменён $($file.Name): $_" }
    }
    $total = $files.Count
    if ($changed -gt 0) { Write-Log "Обновления Steam: игр переведено на «только при запуске»: $changed из $total" }
}

function Get-SteamGameManifests {
    $apps = (Get-Content -LiteralPath (Join-Path $script:Root 'apps.json') -Raw -Encoding UTF8 | ConvertFrom-Json).apps
    $names = @($apps | Where-Object { $_.steamAppId -match '^\d+$' } | ForEach-Object { "appmanifest_$($_.steamAppId).acf" })
    Get-SteamManifests | Where-Object { $_.Name -in $names }
}

function New-SteamJob([string]$Phase) {
    $script:State = 'steam-games'
    $script:UpdateOk = $true
    $script:SteamResult = ''
    $script:SteamJob = @{ id = [guid]::NewGuid().ToString('N'); phase = $Phase
        next = [datetime]::MinValue; until = (Get-Date).AddSeconds(60); result = '' }
}

function Stop-SteamJob([string]$ErrorMessage) {
    $job = $script:SteamJob
    if ($ErrorMessage) { Write-Log "Обновление игр: $ErrorMessage" }
    $job.result = $ErrorMessage
    $job.phase = 'closing'
    $job.until = (Get-Date).AddSeconds(45)
    $script:Message = 'Закрываем Steam и возвращаем защиту.'
}

# Смотрим только записи, появившиеся после запуска Steam для текущей проверки.
function Get-SteamMetadataCheck([datetime]$Since) {
    $check = $null
    foreach ($root in (Get-SteamInstallRoots)) {
        $log = Join-Path $root 'logs\appinfo_log.txt'
        if (-not (Test-Path -LiteralPath $log)) { continue }
        foreach ($line in (Get-Content -LiteralPath $log -Tail 400 -ErrorAction SilentlyContinue)) {
            if ($line -notmatch '^\[([\d-]+ [\d:]+)\] UpdatesJob: finished (\w+)') { continue }
            $result = $Matches[2]
            $at = [datetime]::MinValue
            if ([datetime]::TryParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss', [cultureinfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$at) -and $at -ge $Since) {
                $check = @{ At = $at; Ok = $result -eq 'OK' }
            }
        }
    }
    return $check
}

function Update-SteamMaintenance {
    $job = $script:SteamJob
    $now = Get-Date
    if ($now -lt $job.next -or $job.phase -eq 'restart') { return }
    $job.next = $now.AddSeconds(3)
    $report = $script:LauncherReport
    $fresh = $report -and ($now - $script:LauncherSeen).TotalSeconds -lt 15
    $reserved = $fresh -and [string]$report.steamMaintenanceReady -eq $job.id
    try {
        switch ($job.phase) {
            'reserve' {
                if (-not $reserved -and $now -lt $job.until) { return }
                if (-not $reserved -or $report.session -or $report.game -or $report.endSessionTarget) { throw 'Кокпит занят или лаунчер не подтвердил готовность.' }
                $filter = Get-UwfFilter
                if (-not $filter) { throw 'UWF не отвечает.' }
                if (-not $filter.CurrentEnabled) {
                    Set-Pending 'steam-games'
                    $job.phase = 'prepare'
                    $job.until = $now.AddMinutes(2)
                    return
                }
                Set-Pending 'steam-games' -RequireCommit
                Set-Uwf $false
                $script:Message = 'Перезагрузка для обновления игр.'
                Restart-Pc
                $job.phase = 'restart'
            }
            'prepare' {
                if ($now -ge $job.until) { throw 'Лаунчер не подготовил Steam к обновлению.' }
                if (-not $reserved -or $report.session -or $report.game -or $report.endSessionTarget) { return }
                if (Get-Process -Name steam -ErrorAction SilentlyContinue) { return }
                $filter = Get-UwfFilter
                if (-not $filter -or $filter.CurrentEnabled) { throw 'Steam не запущен: UWF не был выключен.' }
                $job.files = @(Get-SteamGameManifests)
                if (-not $job.files.Count) { throw 'Игры Steam из списка лаунчера не найдены.' }
                Set-Pending 'steam-games-run'
                foreach ($file in $job.files) { [void](Set-SteamManifestBehavior $file 2) }
                $job.started = $now
                $job.clearSince = $null
                $job.until = $now.AddHours(2)
                $job.phase = 'download'
                $script:Message = 'Steam проверяет обновления.'
            }
            'download' {
                if ($now -ge $job.until) { throw 'Очередь Steam не завершилась за два часа.' }
                if (-not $reserved -and $now -ge $job.started.AddMinutes(2)) { throw 'Нет связи с лаунчером.' }
                $gameCheck = Get-SteamMetadataCheck $job.started
                if ((-not $gameCheck.Ok -or -not $report.steamSignedIn) -and $now -ge $job.started.AddMinutes(10)) {
                    throw 'Steam не подтвердил вход в аккаунт и получение данных об играх.'
                }
                if (-not $reserved -or -not $report.steamSignedIn -or -not $gameCheck.Ok) {
                    $job.clearSince = $null
                    $script:Message = 'Steam проверяет обновления.'
                    return
                }
                $remaining = @(foreach ($file in $job.files) {
                    $raw = Get-Content -LiteralPath $file.FullName -Raw -ErrorAction SilentlyContinue
                    if ($raw -notmatch '"StateFlags"\s+"4"' -or $raw -notmatch '"buildid"\s+"[1-9]\d*"' -or
                        (Test-Path -LiteralPath (Join-Path $file.DirectoryName ("downloading\" + ($file.BaseName -replace '^appmanifest_', ''))))) { $file }
                })
                $script:Message = "Обновление игр Steam · осталось $($remaining.Count) из $($job.files.Count)"
                if ($remaining.Count) {
                    $job.clearSince = $null
                    return
                }
                if (-not $job.clearSince) { $job.clearSince = $now }
                if ($now -ge $job.clearSince.AddSeconds(90)) { Stop-SteamJob '' }
            }
            'closing' {
                $filter = Get-UwfFilter
                if (-not $filter) { throw 'Не удалось прочитать состояние UWF.' }
                if (-not $filter.CurrentEnabled) {
                    $steam = @(Get-Process -Name steam -ErrorAction SilentlyContinue)
                    if ($steam.Count) {
                        if ($now -lt $job.until) { return }
                        if (-not $job.forcedStop) {
                            $job.forcedStop = $true
                            $job.until = $now.AddSeconds(10)
                            $job.result = 'Steam не завершился штатно.'
                            $steam | Stop-Process -Force -ErrorAction SilentlyContinue
                            return
                        }
                        $job.result = 'Не удалось закрыть Steam для возврата настройки загрузок.'
                    }
                    else {
                        try {
                            foreach ($file in (Get-SteamGameManifests)) { [void](Set-SteamManifestBehavior $file 1) }
                        }
                        catch { $job.result = "Не удалось вернуть настройку загрузок Steam: $($_.Exception.Message)" }
                    }
                    if ($job.result) { Write-Log $job.result }
                    Set-Uwf $true
                    Set-Pending $(if ($job.result) { 'steam-games-error' } else { 'steam-games-ok' })
                    Restart-Pc
                    $job.phase = 'restart'
                    return
                }
                if (-not $filter.NextEnabled) { Set-Uwf $true }
                Set-Pending '' -RequireCommit
                $script:State = 'idle'
                $script:UpdateOk = -not $job.result
                $script:Message = $(if ($job.result) { $job.result } else { 'Проверка Steam завершена, UWF включён.' })
                $script:SteamResult = $script:Message
                $script:SteamJob = $null
            }
        }
    }
    catch {
        if ($job.phase -eq 'closing') {
            $job.result = "Не удалось завершить обслуживание: $($_.Exception.Message)"
            $script:Message = $job.result
            $script:UpdateOk = $false
            $job.next = $now.AddSeconds(30)
            Write-Log $job.result
        }
        elseif ($job.phase -eq 'reserve' -and -not (Get-Pending)) {
            $script:State = 'idle'
            $script:UpdateOk = $false
            $script:Message = $_.Exception.Message
            $script:SteamJob = $null
        }
        else { Stop-SteamJob $_.Exception.Message }
    }
}

function Test-AdminSource([System.Net.IPAddress]$Remote) {
    if (-not $Remote) { return $false }
    if ($Remote.IsIPv4MappedToIPv6) { $Remote = $Remote.MapToIPv4() }
    $ip = $Remote.ToString()
    if ($script:AdminExtraIps -contains $ip) { return $true }
    if ($env:COMPUTERNAME -eq $script:AdminComputer -and [System.Net.IPAddress]::IsLoopback($Remote)) { return $true }
    # 1. Адреса по имени: при несовпадении узнаём заново, вдруг адрес сменился
    foreach ($fresh in $false, $true) {
        if ($fresh -or (Get-Date) -ge $script:AdminIpsUntil) {
            try { $script:AdminIps = @([System.Net.Dns]::GetHostAddresses($script:AdminComputer) | ForEach-Object { $(if ($_.IsIPv4MappedToIPv6) { $_.MapToIPv4() } else { $_ }).ToString() }) }
            catch { $script:AdminIps = @() }
            # Пустой ответ не запоминаем
            $script:AdminIpsUntil = $(if ($script:AdminIps.Count -gt 0) { (Get-Date).AddMinutes(5) } else { [datetime]::MinValue })
        }
        if ($script:AdminIps -contains $ip) { return $true }
    }
    # 2. Имя по адресу
    $name = ''
    try { $name = ([System.Net.Dns]::GetHostEntry($Remote).HostName -split '\.')[0] } catch { }
    if ($name -and $name -eq $script:AdminComputer) { return $true }
    Write-Log "Проверка источника: команда с $ip, адреса $($script:AdminComputer): $($script:AdminIps -join ', '), имя по адресу: $(if ($name) { $name } else { 'не найдено' })"
    return $false
}

. "$PSScriptRoot\Maintenance.ps1"
$script:controlSeen=@{}
$script:EnrollmentKey=$null
if($env:COMPUTERNAME -ceq 'SIMRACE-13'){
    try { $script:EnrollmentKey=[Security.Cryptography.RSACng]::new(2048) }
    catch { Write-Log 'NetBird enrollment unavailable' }
}
function Get-ControlPending {
 if($script:controlPending -and ($script:controlPending.until -lt [datetime]::UtcNow.Ticks -or $script:LauncherReport.maintenance.id -eq $script:controlPending.id)){$script:controlPending=$null}
 return $script:controlPending
}
function Invoke-NetRequest($Request, [System.Net.IPAddress]$Remote) {
    if($Request.action -eq 'maintenance'){
        if(!(Test-AdminSource $Remote) -or !(Test-ControlRequest $Request)){return @{ok=$false;error='Нет доступа или неверная подпись'}}
        $session=Get-SessionReport
        if(!$session -or !$script:LauncherReport.maintenanceReady){return @{ok=$false;error='Нет актуального лаунчера'}}
        if($session.active -or $session.game -or (Get-BusyReason) -or $script:SteamJob -or $script:State -ne 'idle' -or (Get-Pending)){return @{ok=$false;error='Кокпит занят'}}
        if($Request.mode -in 'clean','apply' -and (!$script:StatusFilter -or $script:StatusFilter.CurrentEnabled)){return @{ok=$false;error='Проверьте UWF'}}
        foreach($k in @($script:controlSeen.Keys)){if($script:controlSeen[$k] -lt [datetime]::UtcNow.Ticks){$script:controlSeen.Remove($k)}}
        if($script:controlSeen.ContainsKey($Request.id)){return @{ok=$false;error='Повтор запроса'}}
        $script:controlSeen[$Request.id]=[long]$Request.until
        if($Request.mode -cin 'netbird13','birdenroll13'){
            if(!$script:SystemManagementAvailable -or $env:COMPUTERNAME -cne 'SIMRACE-13' -or $Request.preview -or $Request.choice -or $script:LauncherReport.gameRunning){return @{ok=$false;error='Недоступно для этого ПК'}}
            if($Request.mode -ceq 'netbird13' -and $Request.payload){return @{ok=$false;error='Unexpected data'}}
            if($Request.mode -ceq 'birdenroll13' -and (!$script:EnrollmentKey -or $Request.payload.Length -ne 344)){return @{ok=$false;error='Invalid enrollment'}}
            if($script:StatusFilter.CurrentEnabled -ne $false -or $script:StatusFilter.NextEnabled -ne $false){return @{ok=$false;error='Требуется режим обслуживания'}}
            $jobResult=Start-SystemOperation @{operation=$Request.mode;requestId=$Request.id;parameters=@{sealed=$Request.payload}} "Control/$Remote" -SignedNetBird
            if(!$jobResult.ok){return $jobResult}
            return @{ok=$true;id=$Request.id}
        }
        $script:controlPending=$Request
        Write-Log "Control $($Request.id) $($Request.mode) $($Request.choice) $Remote"
        return @{ok=$true;id=$Request.id}
    }
    if ($Request.action -in 'system-command','system-details') {
        if (-not (Test-AdminSource $Remote)) { return @{ok=$false;error='Доступ только с управляющего ПК'} }
        if (-not $script:SystemManagementAvailable) { return @{ok=$false;error='Обнови агент: системное управление недоступно'} }
        if ($Request.action -eq 'system-details') {
            $record=$script:SystemLast
            if (-not $record -or $record.id -cne [string]$Request.operationId) { return @{ok=$false;error='Результат отсутствует или заменён. Обнови данные'} }
            return @{ok=$true;operation=(Get-SystemOperationSnapshot);result=$record.result}
        }
        return Start-SystemOperation $Request ("$Remote/" + ([string]$Request.initiator).Substring(0,[Math]::Min(80,([string]$Request.initiator).Length)))
    }
    if ($script:SystemManagementAvailable -and (Test-SystemBusy) -and $Request.action -notin 'status','stats','launch-options') { return @{ok=$false;error='Дождись завершения системной операции'} }
    if ($script:CloseGameCmd -and $Request.action -in 'update','lock','unlock','reboot','shutdown','steam-games','start-session','end-session','launch-game','open-radmin') { return @{ ok = $false; error = 'Дождись закрытия игры.' } }
    if ($script:CancelLaunchCmd -and $Request.action -in 'update', 'lock', 'unlock', 'reboot', 'shutdown', 'steam-games', 'start-session', 'end-session', 'minimize-launcher', 'restore-launcher', 'launch-game', 'open-radmin') { return @{ ok = $false; error = 'Дождись отмены запуска игры.' } }
    if ($script:RadminCmd -and $Request.action -in 'update', 'lock', 'unlock', 'reboot', 'shutdown', 'steam-games', 'start-session', 'end-session', 'minimize-launcher', 'restore-launcher', 'launch-game') { return @{ ok = $false; error = 'Дождись открытия Radmin VPN.' } }
    if ($script:LaunchGameCmd -and $Request.action -in 'update', 'lock', 'unlock', 'reboot', 'shutdown', 'steam-games', 'start-session', 'end-session', 'minimize-launcher', 'restore-launcher') { return @{ ok = $false; error = 'Дождись подтверждения запуска игры.' } }
    if ($script:StartSessionCmd -and $Request.action -in 'update', 'lock', 'unlock', 'reboot', 'shutdown', 'steam-games') {
        return @{ ok = $false; error = 'Дождись подтверждения начала сеанса.' }
    }
    switch ([string]$Request.action) {
        'status' {
            $filter = $script:StatusFilter
            $data = $script:OverlayData
            return @{
                observedAt = [datetime]::UtcNow.ToString('o')
                supportsSystemManagement = [bool]$script:SystemManagementAvailable
                systemOperation = $(if($script:SystemManagementAvailable){Get-SystemOperationSnapshot}else{$null})
                systemUpdateLock = $script:SystemTelemetry
                ok = $true; computer = $env:COMPUTERNAME; version = Get-InstalledVersion; state = $script:State
                message = $script:Message; updateOk = $script:UpdateOk
                steamResult = $script:SteamResult
                uwfNow = [bool]($filter -and $filter.CurrentEnabled); uwfNext = [bool]($filter -and $filter.NextEnabled)
                usedMb = $data.usedMb; freeMb = $data.freeMb; pages = @($data.pages); busy = Get-BusyReason
                pending = $(if ($script:State -eq 'waiting-idle') { $script:WaitAction } else { '' })
                closingGame = [bool]$script:CloseGameCmd
                closeGameError = $script:CloseGameError
                closeGameTarget = $script:CloseGameLastTarget
                gameRunning = [bool]$script:LauncherReport.gameRunning
                supportsGameClose = [bool]$script:LauncherReport.supportsGameClose
                gameTarget = [string]$script:LauncherReport.gameTarget
                volumePending = [bool]$script:VolumeCmd
                volumeError = $script:VolumeError
                endingSession = [bool]$script:EndSessionCmd
                startingSession = [bool]$script:StartSessionCmd
                startSessionError = $script:StartSessionError
                supportsRemoteRadmin = [bool]$script:LauncherReport.supportsRemoteRadmin
                openingRadmin = [bool]$script:RadminCmd
                radminError = $script:RadminError
                radminOpenedAt = $script:RadminOpenedAt
                steamAccountDiagnostic = $script:LauncherReport.steamAccountDiagnostic
                supportsRemoteLaunch = [bool]($script:LauncherReport.launchCatalog -and $script:LauncherReport.launchWithoutAccount -and [int]$script:LauncherReport.steamLaunchPolicy -ge 2)
                supportsLaunchCancel = [bool]$script:LauncherReport.supportsLaunchCancel
                pendingLaunchId = $(if ($script:LaunchGameCmd) { $script:LaunchGameCmd.id } else { [string]$script:LauncherReport.remoteLaunch.id })
                cancellingLaunch = [bool]$script:CancelLaunchCmd
                cancelLaunchError = $script:CancelLaunchError
                cancelLaunchTargetId = $script:CancelLaunchLastId
                launchingGame = [bool]$script:LaunchGameCmd
                launchGameError = $script:LaunchGameError
                remoteLaunch = $script:LauncherReport.remoteLaunch
                launcherRestoring = [bool]($script:MinimizeCmd -and $script:MinimizeCmd.mode -eq 'restore')
                launcherMinimizing = [bool]($script:MinimizeCmd -and $script:MinimizeCmd.mode -ne 'restore')
                supportsLauncherRestore = [bool]$script:LauncherReport.supportsLauncherRestore
                launcherMinimized = [bool]($script:LauncherReport.launcherMinimized -and ((Get-Date) - $script:LauncherSeen).TotalSeconds -lt 15)
                minimizeError = $script:MinimizeError
                controlVolumes = @($script:ControlVolumes)
                controlFree = [IO.DriveInfo]::new($env:SystemDrive).AvailableFreeSpace
                controlReady = [bool]$script:LauncherReport.maintenanceReady
                controlResult = $(if($script:LauncherReport.maintenance -and (Get-SessionReport) -and (Test-AdminSource $Remote)){$script:LauncherReport.maintenance})
                session = Get-SessionReport
                uwfKnown = [bool]$filter
                telemetryAt = $(if ($script:TelemetryAt) { $script:TelemetryAt.ToString('o') } else { '' })
                lanIps = @($script:LanIps)
                lanIpsKnown = [bool]$script:LanIpsKnown
                pinRevision = [string]$script:PinConfig.id
                pinPublicKey = [string]$script:PinPublicKey
                enrollmentPublic = $(if($script:EnrollmentKey -and (Test-AdminSource $Remote)){$script:EnrollmentKey.ToXmlString($false)})
                macs = @($script:WakeMacs)
            }
        }
        'stats' {
            # Записи за последние дни, не больше 31
            $days = [math]::Max(1, [math]::Min(31, [int]$(if ($Request.days) { $Request.days } else { 31 })))
            return @{ ok = $true; computer = $env:COMPUTERNAME; records = @(Get-StatLines $days) }
        }
        'set-admin-pin' {
            if ($env:COMPUTERNAME -ieq 'SIMRACE-14' -or $script:AdminComputer -ine 'SIMRACE-14' -or -not (Test-AdminSource $Remote)) { return @{ok=$false;error='Смена PIN принимается только от SIMRACE-14.'} }
            Receive-LauncherPin ([string]$Request.payload)
            return @{ok=$true;pinRevision=[string]$script:PinConfig.id}
        }
        'close-game' {
            if (-not (Test-AdminSource $Remote)) { return @{ ok = $false; error = 'Команда разрешена только управляющему ПК.' } }
            if (-not $script:LauncherReport.supportsGameClose -or ((Get-Date) - $script:LauncherSeen).TotalSeconds -ge 15) { return @{ ok = $false; error = 'Обнови лаунчер на кокпите и дождись подключения.' } }
            $target = [string]$Request.target
            if (-not $target) { return @{ ok = $false; error = 'Не указана закрываемая игра.' } }
            if ($script:CloseGameCmd) {
                if ($script:CloseGameCmd.target -cne $target) { return @{ ok = $false; error = 'Закрывается другая игра.' } }
                return @{ ok = $true; closingGame = $true }
            }
            if ($script:CancelLaunchCmd -or $script:LaunchGameCmd -or $script:RadminCmd -or $script:StartSessionCmd -or $script:EndSessionCmd -or $script:SteamJob -or $script:State -ne 'idle') { return @{ ok = $false; error = 'Кокпит выполняет другую команду.' } }
            if ($target -cne [string]$script:LauncherReport.gameTarget) { return @{ ok = $false; error = 'Игра уже изменилась. Обнови список и повтори команду.' } }
            if (-not $script:LauncherReport.gameRunning) { return @{ ok = $false; error = 'Игра ещё не запущена. Используй отмену запуска.' } }
            $script:CloseGameLastTarget = $target
            $script:CloseGameError = ''
            $script:CloseGameCmd = @{ id = [guid]::NewGuid().ToString('N'); target = $target; expires = [string][datetime]::UtcNow.AddSeconds(30).Ticks }
            return @{ ok = $true; closingGame = $true }
        }
        'cancel-launch' {
            if (-not (Test-AdminSource $Remote)) { return @{ ok = $false; error = 'Команда разрешена только управляющему ПК.' } }
            if (-not $script:LauncherReport.supportsLaunchCancel -or ((Get-Date) - $script:LauncherSeen).TotalSeconds -ge 15) { return @{ ok = $false; error = 'Обнови лаунчер на кокпите и дождись подключения.' } }
            $launchId = [string]$Request.launchId
            if (-not $launchId) { return @{ ok = $false; error = 'Не указан отменяемый запуск.' } }
            if ($script:CancelLaunchCmd) {
                if ($script:CancelLaunchCmd.launchId -cne $launchId) { return @{ ok = $false; error = 'Отменяется другой запуск.' } }
                return @{ ok = $true; cancellingLaunch = $true }
            }
            if ($script:CancelLaunchLastId -ceq $launchId) { return @{ ok = (-not $script:CancelLaunchError); error = $script:CancelLaunchError; duplicate = $true } }
            $pending = $script:LaunchGameCmd -and $script:LaunchGameCmd.id -ceq $launchId
            $starting = $script:LauncherReport.remoteLaunch.id -ceq $launchId -and $script:LauncherReport.remoteLaunch.state -in 'launching', 'waiting-account'
            if (-not $pending -and -not $starting) { return @{ ok = $false; error = 'Запуск уже закончился или состояние изменилось.' } }
            $script:CancelLaunchLastId = $launchId
            $script:CancelLaunchError = ''
            $script:CancelLaunchCmd = @{ id = [guid]::NewGuid().ToString('N'); launchId = $launchId; expires = [string]([datetime]::UtcNow.AddSeconds(30).Ticks) }
            return @{ ok = $true; cancellingLaunch = $true }
        }
        'open-radmin' {
            if (-not (Test-AdminSource $Remote)) { return @{ ok = $false; error = 'Команда разрешена только управляющему ПК.' } }
            if (-not $script:LauncherReport.supportsRemoteRadmin -or ((Get-Date) - $script:LauncherSeen).TotalSeconds -ge 15) { return @{ ok = $false; error = 'Обнови лаунчер на кокпите и дождись подключения.' } }
            if ($script:SteamJob -or $script:EndSessionCmd -or $script:StartSessionCmd -or $script:MinimizeCmd -or $script:LaunchGameCmd -or $script:State -ne 'idle' -or (Get-Pending)) { return @{ ok = $false; error = 'Кокпит выполняет другую команду.' } }
            if ($script:RadminCmd) { return @{ ok = $true; openingRadmin = $true } }
            $script:RadminError = ''
            $script:RadminOpenedAt = ''
            $script:RadminCmd = @{ id = [guid]::NewGuid().ToString('N'); expires = [string]([datetime]::UtcNow.AddSeconds(30).Ticks) }
            return @{ ok = $true; openingRadmin = $true }
        }
        'launch-options' {
            if (-not (Test-AdminSource $Remote)) { return @{ ok = $false; error = 'Команда разрешена только управляющему ПК.' } }
            if ([int]$script:LauncherReport.steamLaunchPolicy -lt 2 -or -not $script:LauncherReport.launchWithoutAccount -or -not $script:LauncherReport.launchCatalog -or ((Get-Date) - $script:LauncherSeen).TotalSeconds -ge 15) { return @{ ok = $false; error = 'Обнови лаунчер на кокпите и дождись подключения.' } }
            return @{ ok = $true; games = @($script:LauncherReport.launchCatalog.games) }
        }
        'launch-game' {
            if (-not (Test-AdminSource $Remote)) { return @{ ok = $false; error = 'Команда разрешена только управляющему ПК.' } }
            if ([int]$script:LauncherReport.steamLaunchPolicy -lt 2 -or -not $script:LauncherReport.launchWithoutAccount -or -not $script:LauncherReport.launchCatalog -or ((Get-Date) - $script:LauncherSeen).TotalSeconds -ge 15) { return @{ ok = $false; error = 'Обнови лаунчер на кокпите и дождись подключения.' } }
            $key = [string]$Request.gameId
            $requestId = [string]$Request.requestId
            if ($requestId -notmatch '^[a-zA-Z0-9-]{8,80}$') { return @{ ok = $false; error = 'Некорректный номер запроса.' } }
            if ($script:LaunchGameRequestId -eq $requestId) {
                if ($script:LaunchGameRequestKey -cne $key) { return @{ ok = $false; error = 'Номер запроса уже использован.' } }
                return @{ ok = $true; duplicate = $true; launchingGame = [bool]$script:LaunchGameCmd; error = $script:LaunchGameError }
            }
            if ($script:LaunchGameCmd -or $script:RadminCmd -or $script:SteamJob -or $script:EndSessionCmd -or $script:StartSessionCmd -or $script:MinimizeCmd -or $script:State -ne 'idle' -or (Get-Pending)) { return @{ ok = $false; error = 'Кокпит выполняет другую команду.' } }
            if ($script:LauncherReport.game -or $script:LauncherReport.paused) { return @{ ok = $false; error = 'На кокпите запущена игра или включена пауза.' } }
            $game = @($script:LauncherReport.launchCatalog.games | Where-Object { $_.id -ceq [string]$Request.gameId }) | Select-Object -First 1
            if (-not $game) { return @{ ok = $false; error = 'Игра не найдена на этом ПК.' } }
            if (@($game.notices).Count -gt 0 -and $Request.noticesReviewed -ne $true) { return @{ ok = $false; error = 'Подтверди напоминания перед запуском.' } }
            $script:LaunchGameRequestId = $requestId
            $script:LaunchGameRequestKey = $key
            $script:LaunchGameError = ''
            $script:LaunchGameCmd = @{ id = [guid]::NewGuid().ToString('N'); gameId = [string]$game.id; noticesReviewed = [bool]$Request.noticesReviewed; target = [string]$script:LauncherReport.endSessionTarget; expires = [string]([datetime]::UtcNow.AddSeconds(30).Ticks) }
            return @{ ok = $true; launchingGame = $true }
        }
        'start-session' {
            if (-not (Test-AdminSource $Remote)) {
                return @{ ok = $false; error = "Команда принимается только с $($script:AdminComputer)." }
            }
            if ($script:SteamJob -or $script:EndSessionCmd -or $script:State -ne 'idle' -or (Get-Pending)) {
                return @{ ok = $false; error = 'Кокпит выполняет обслуживание или другую команду.' }
            }
            if (-not $script:LauncherReport -or ((Get-Date) - $script:LauncherSeen).TotalSeconds -ge 15) {
                return @{ ok = $false; error = 'Лаунчер на кокпите не отвечает.' }
            }
            if (-not $script:LauncherReport.PSObject.Properties['supportsSessionStart']) {
                return @{ ok = $false; error = 'Обнови лаунчер на этом кокпите.' }
            }
            if (-not $script:LauncherReport.supportsSessionStart) {
                return @{ ok = $false; error = 'Учёт сеансов отключён на этом кокпите.' }
            }
            if ($script:StartSessionCmd) { return @{ ok = $true; startingSession = $true } }
            if ($script:LauncherReport.session) {
                return @{ ok = $true; alreadyStarted = $true }
            }
            if ($script:LauncherReport.game) { return @{ ok = $false; error = 'На кокпите уже запущена игра.' } }
            $script:StartSessionCmd = @{ id = [guid]::NewGuid().ToString('N'); expires = [string]([datetime]::UtcNow.AddSeconds(30).Ticks) }
            $script:StartSessionError = ''
            Write-Log "Запрос начала сеанса с $Remote"
            return @{ ok = $true; startingSession = $true }
        }
        'end-session' {
            if (-not (Test-AdminSource $Remote)) {
                Write-Log "Отказано: завершение сеанса с $Remote, а не с $($script:AdminComputer)"
                return @{ ok = $false; error = "Команда принимается только с $($script:AdminComputer)." }
            }
            if ($script:EndSessionCmd) { return @{ ok = $true; endingSession = $true } }
            if ($script:StartSessionCmd) { return @{ ok = $false; error = 'Дождись подтверждения начала сеанса.' } }
            if ('idle', 'waiting-idle' -notcontains $script:State) {
                return @{ ok = $false; error = 'Кокпит уже выполняет другую команду.' }
            }
            if (-not $script:LauncherReport -or ((Get-Date) - $script:LauncherSeen).TotalSeconds -ge 15) {
                return @{ ok = $false; error = 'Лаунчер на кокпите не отвечает.' }
            }
            if (-not $script:LauncherReport.PSObject.Properties['endSessionTarget']) {
                return @{ ok = $false; error = 'Обнови лаунчер на этом кокпите.' }
            }
            $target = [string]$script:LauncherReport.endSessionTarget
            if (-not $target) { return @{ ok = $true; alreadyEnded = $true } }
            $script:EndSessionCmd = @{ id = [guid]::NewGuid().ToString('N'); target = $target; expires = [string]([datetime]::UtcNow.AddSeconds(30).Ticks) }
            $script:Message = ''
            $script:UpdateOk = $true
            Write-Log "Запрос завершения сеанса с $Remote"
            return @{ ok = $true; endingSession = $true }
        }
        'steam-games' {
            if (-not (Test-AdminSource $Remote)) {
                return @{ ok = $false; error = "Команда принимается только с $($script:AdminComputer)." }
            }
            if ($script:SteamJob) { return @{ ok = $true; state = $script:State } }
            if ($script:StartSessionCmd -or $script:State -ne 'idle' -or (Get-Pending)) { return @{ ok = $false; error = 'Кокпит уже выполняет другую команду.' } }
            $report = $script:LauncherReport
            if (-not $report -or ((Get-Date) - $script:LauncherSeen).TotalSeconds -ge 15) {
                return @{ ok = $false; error = 'Лаунчер на кокпите не отвечает.' }
            }
            if (-not $report.PSObject.Properties['steamMaintenanceReady']) {
                return @{ ok = $false; error = 'Обнови лаунчер на этом кокпите.' }
            }
            if ($report.session -or $report.game -or $report.endSessionTarget -or $script:EndSessionCmd) {
                return @{ ok = $false; error = 'Кокпит занят.' }
            }
            if (-not (Get-UwfFilter)) { return @{ ok = $false; error = 'UWF на этом компьютере недоступен.' } }
            if (-not @(Get-SteamGameManifests).Count) { return @{ ok = $false; error = 'Игры Steam из списка лаунчера не найдены.' } }
            New-SteamJob 'reserve'
            $script:Message = 'Подготовка к обновлению игр.'
            Write-Log "Запрос обновления игр Steam с $Remote"
            return @{ ok = $true; state = $script:State }
        }
        { $_ -in 'minimize-launcher', 'restore-launcher' } {
            if (-not (Test-AdminSource $Remote)) {
                Write-Log "Отказано: сворачивание лаунчера с $Remote, а не с $($script:AdminComputer)"
                return @{ ok = $false; error = "Команда принимается только с $($script:AdminComputer)." }
            }
            if ($script:SteamJob) { return @{ ok = $false; error = 'Идёт обновление игр Steam.' } }
            if (-not $script:LauncherReport -or ((Get-Date) - $script:LauncherSeen).TotalSeconds -ge 15) {
                return @{ ok = $false; error = 'Лаунчер на кокпите не отвечает.' }
            }
            if (-not $script:LauncherReport.PSObject.Properties['launcherMinimized']) {
                return @{ ok = $false; error = 'Обнови лаунчер на этом кокпите.' }
            }
            $mode = $(if ($Request.action -eq 'restore-launcher') { 'restore' } else { 'minimize' })
            if ($mode -eq 'restore' -and -not $script:LauncherReport.supportsLauncherRestore) { return @{ ok = $false; error = 'Обнови лаунчер на этом кокпите для разворачивания.' } }
            if ($script:MinimizeCmd -and [string]$script:MinimizeCmd.mode -ne $mode) { return @{ ok = $false; error = 'Дождись предыдущей команды окна лаунчера.' } }
            if (-not $script:MinimizeCmd) {
                $script:MinimizeCmd = @{ mode = $mode; id = [guid]::NewGuid().ToString('N'); expires = [string]([datetime]::UtcNow.AddSeconds(30).Ticks) }
                $script:MinimizeError = ''
                Write-Log "Запрос сворачивания лаунчера с $Remote"
            }
            return @{ ok = $true; launcherMinimizing = $true }
        }
        'volume' {
            if (-not (Test-AdminSource $Remote)) {
                Write-Log "Отказано: громкость с $Remote, а не с $($script:AdminComputer)"
                return @{ ok = $false; error = "Команда принимается только с $($script:AdminComputer)." }
            }
            # Значение от 0 до 100 или пусто: эту громкость не меняем
            $levels = @{}
            foreach ($name in 'system', 'game', 'mumble') {
                $value = $Request.$name
                if ($null -ne $value -and "$value" -ne '') { $levels[$name] = [math]::Max(0, [math]::Min(100, [int]$value)) }
            }
            $script:VolumeError = ''
            $script:VolumeCmd = @{ id = [guid]::NewGuid().ToString('N'); system = $levels['system']; game = $levels['game']; mumble = $levels['mumble'] }
            Write-Log "Громкость с $Remote`: система $($levels['system']), игра $($levels['game']), Mumble $($levels['mumble'])"
            return @{ ok = $true }
        }
        { $_ -eq 'lock' -or $_ -eq 'unlock' -or $_ -eq 'reboot' -or $_ -eq 'shutdown' } {
            $action = [string]$Request.action
            if (-not (Test-AdminSource $Remote)) {
                Write-Log "Отказано: команда «$action» пришла с $Remote, а не с $($script:AdminComputer)"
                return @{ ok = $false; error = "Команда принимается только с $($script:AdminComputer)." }
            }
            if ($action -ne 'reboot' -and $action -ne 'shutdown' -and -not (Get-UwfFilter)) { return @{ ok = $false; error = 'UWF на этом компьютере нет.' } }
            if ($script:State -eq 'idle') {
                $script:State = 'waiting-idle'
                $script:WaitAction = $action
                $script:IdleNext = [datetime]::MinValue
                $script:Message = ''
                $script:UpdateOk = $true
                $script:LastBusy = ''
                Write-Log "$($script:WaitTitles[$action]) по сети: команда с $Remote"
            }
            elseif ($script:State -ne 'waiting-idle' -or $script:WaitAction -ne $action) {
                return @{ ok = $false; error = "Кокпит занят другой командой: $($script:State) $($script:WaitAction)" }
            }
            if ($Request.force) {
                $script:ForceUpdate = $true
                $script:IdleNext = [datetime]::MinValue
                Write-Log "$($script:WaitTitles[$action]) по сети: без ожидания конца сеанса"
            }
            return @{ ok = $true; state = $script:State }
        }
        'update' {
            if (-not (Test-AdminSource $Remote)) { return @{ ok = $false; error = 'Команда разрешена только управляющему ПК.' } }
            if ($script:SteamJob) { return @{ ok = $false; error = 'Идёт обновление игр Steam.' } }
            if ($script:State -eq 'waiting-idle' -and $script:WaitAction -ne 'update') {
                return @{ ok = $false; error = "Кокпит ждёт другую команду: $($script:WaitAction)" }
            }
            if ($script:State -eq 'idle') {
                $script:State = 'waiting-idle'
                $script:WaitAction = 'update'
                $script:IdleNext = [datetime]::MinValue
                $script:Message = ''
                $script:UpdateOk = $true
                $script:LastBusy = ''
                Write-Log 'Обновление по сети: команда получена'
            }
            # Администратор решил не ждать: обновляемся при следующей проверке, даже если кокпит занят
            if ($Request.force -and $script:State -eq 'waiting-idle') {
                $script:ForceUpdate = $true
                $script:IdleNext = [datetime]::MinValue
                Write-Log 'Обновление по сети: без ожидания конца сеанса'
            }
            return @{ ok = $true; state = $script:State }
        }
        default { throw 'Неизвестная команда.' }
    }
}

# ---------- Команды ----------

function Get-InstalledVersion {
    $file = Join-Path $script:Root 'version.txt'
    if (Test-Path -LiteralPath $file) { return ([string](Get-Content -LiteralPath $file -Raw)).Trim() }
    return 'нет данных'
}

function Test-PinConfig($Config) {
    try {
        return ($Config.id -match '^[a-f0-9]{32}$' -and [long]$Config.revision -gt 0 -and
            ([Convert]::FromBase64String([string]$Config.salt)).Length -eq 16 -and
            ([Convert]::FromBase64String([string]$Config.hash)).Length -eq 32)
    } catch { return $false }
}

function Get-PrivatePinFile {
    return (Join-Path (Split-Path -Parent (Get-StateFile)) 'admin-pin.dat')
}

function Protect-PinBytes([byte[]]$Bytes, [bool]$Decrypt) {
    Add-Type -AssemblyName System.Security
    if ($Decrypt) { return [Security.Cryptography.ProtectedData]::Unprotect($Bytes, $null, [Security.Cryptography.DataProtectionScope]::LocalMachine) }
    return [Security.Cryptography.ProtectedData]::Protect($Bytes, $null, [Security.Cryptography.DataProtectionScope]::LocalMachine)
}

function Get-LauncherPinConfig {
    if ($script:PinLoaded) { return $script:PinConfig }
    $file = Get-PrivatePinFile
    $config = $null
    if (Test-Path -LiteralPath $file) {
        $clear = Protect-PinBytes ([IO.File]::ReadAllBytes($file)) $true
        $config = [Text.Encoding]::UTF8.GetString($clear) | ConvertFrom-Json -ErrorAction Stop
        if (-not (Test-PinConfig $config)) { throw 'Повреждена настройка PIN. Войди с паролем Windows.' }
    }
    $script:PinConfig = $config
    $script:PinLoaded = $true
    return $config
}

function Save-LauncherPinConfig($Config) {
    if (-not (Test-PinConfig $Config)) { throw 'Некорректная настройка PIN.' }
    $file = Get-PrivatePinFile
    $previous = $(if (Test-Path -LiteralPath $file) { [IO.File]::ReadAllBytes($file) } else { $null })
    $bytes = Protect-PinBytes ([Text.Encoding]::UTF8.GetBytes(($Config | ConvertTo-Json -Compress))) $false
    $temp = "$file.new"
    try {
        [IO.File]::WriteAllBytes($temp, [byte[]]$bytes)
        if (Test-Path -LiteralPath $file) { [IO.File]::Replace($temp, $file, "$file.bak") }
        else { [IO.File]::Move($temp, $file) }
        if ($env:SystemDrive -and $file.StartsWith("$env:SystemDrive\", [StringComparison]::OrdinalIgnoreCase)) {
            $filter = Get-UwfFilter
            if ($filter -and $filter.CurrentEnabled) {
                & $script:Uwfmgr file commit $file | Out-Null
                if ($LASTEXITCODE -ne 0) { throw 'UWF не сохранила PIN. Код не изменён.' }
            }
        }
    }
    catch {
        if ($null -ne $previous) { [IO.File]::WriteAllBytes($file, [byte[]]$previous) }
        elseif (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
        throw
    }
    finally { foreach ($extra in @($temp, "$file.bak")) { if (Test-Path -LiteralPath $extra) { Remove-Item -LiteralPath $extra -Force } } }
    $script:PinConfig = $Config
    $script:PinLoaded = $true
    $script:Token = $null
    $script:TokenUntil = [datetime]::MinValue
}

function New-LauncherPinConfig([string]$Pin) {
    if ($Pin -notmatch '^[0-9]{4}$') { throw 'Нужны ровно четыре цифры.' }
    $salt = New-Object byte[] 16
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($salt) } finally { $rng.Dispose() }
    $derive = [Security.Cryptography.Rfc2898DeriveBytes]::new($Pin, $salt, 100000)
    try { $hash = $derive.GetBytes(32) } finally { $derive.Dispose() }
    $previous = Get-LauncherPinConfig
    $revision = [Math]::Max([datetime]::UtcNow.Ticks, ([long]$previous.revision + 1))
    return [pscustomobject]@{ id=[guid]::NewGuid().ToString('N'); revision=[string]$revision; salt=[Convert]::ToBase64String($salt); hash=[Convert]::ToBase64String($hash) }
}

function Initialize-PinKey {
    if (-not $script:PinKey) {
        $script:PinKey = [Security.Cryptography.RSACryptoServiceProvider]::new(2048)
        $script:PinKey.PersistKeyInCsp = $false
        $script:PinPublicKey = $script:PinKey.ToXmlString($false)
    }
}

function Receive-LauncherPin([string]$Payload) {
    if (-not $script:PinKey -or $Payload.Length -gt 512) { throw 'Некорректная передача PIN.' }
    $clear = $script:PinKey.Decrypt([Convert]::FromBase64String($Payload), $true)
    $config = [Text.Encoding]::UTF8.GetString($clear) | ConvertFrom-Json -ErrorAction Stop
    if (-not (Test-PinConfig $config)) { throw 'Некорректная настройка PIN.' }
    $current = Get-LauncherPinConfig
    if ($current -and [long]$config.revision -le [long]$current.revision) {
        if ($config.id -ceq $current.id -and $config.hash -ceq $current.hash -and $config.salt -ceq $current.salt) { return }
        throw 'Устаревшая настройка PIN отклонена.'
    }
    Save-LauncherPinConfig $config
}

# Only PC 14 sends updates. Worker uses the existing bounded identity-checked transport.
# No PIN/verifier is exposed by status or sent unencrypted over the network.
function Update-PinSync {
    if ($env:COMPUTERNAME -ine 'SIMRACE-14' -or $script:AdminComputer -ine 'SIMRACE-14') { return }
    try { $config = Get-LauncherPinConfig } catch { return }
    if (-not $config) { return }
    if ($script:PinSyncJob -and $script:PinSyncJob.Async.IsCompleted) {
        $job = $script:PinSyncJob; $script:PinSyncJob = $null
        try {
            $result = @($job.Ps.EndInvoke($job.Async))[0]
            if ($result -and $job.Revision -eq $config.id) { $script:PinSyncSummary = $result }
        } catch { $script:PinSyncSummary = @{ updated=0; total=0; error='Ошибка синхронизации PIN. Повторим автоматически.' } }
        finally { $job.Ps.Dispose() }
    }
    if ($script:PinSyncJob -or (Get-Date) -lt $script:PinSyncNext) { return }
    $script:PinSyncNext = (Get-Date).AddSeconds(30)
    try {
        $club = (Get-Content (Join-Path $script:Root 'apps.json') -Raw -Encoding UTF8 | ConvertFrom-Json).club
        $count = $(if ($club.computers) { [int]$club.computers } else { 14 })
        $names = @(1..$count | ForEach-Object { "SIMRACE-$_" } | Where-Object { $_ -ine $env:COMPUTERNAME })
        . (Join-Path $script:Root 'CockpitNetwork.ps1')
        $addressFile = $(if (Test-Path 'Z:\') { 'Z:\SIMRACE\fleet-addresses.json' } else { Join-Path $env:ProgramData 'SIMRACE\fleet-addresses.json' })
        $worker = [powershell]::Create()
        [void]$worker.AddScript({
            param($Names,$Config,$Transport,$Port,$AddressFile,$ProfileFile,$Admin,$Count)
            $query = [scriptblock]::Create($Transport)
            $initial = & $query $Names $Port '{"action":"status"}' '' @{} $AddressFile $ProfileFile $Admin $Count
            $lines=@{}; $done=@(); $errors=@{}
            foreach ($name in $Names) {
                try {
                    $data = $initial.Results[$name] | ConvertFrom-Json -ErrorAction Stop
                    if (-not $data.ok) { throw 'Нет связи' }
                    if ($data.pinRevision -ceq $Config.id) { $done += $name; continue }
                    if (-not $data.pinPublicKey) { throw 'Обнови агент кокпита' }
                    $rsa = [Security.Cryptography.RSACryptoServiceProvider]::new(2048)
                    $rsa.PersistKeyInCsp = $false
                    try {
                        $rsa.FromXmlString([string]$data.pinPublicKey)
                        $cipher = $rsa.Encrypt([Text.Encoding]::UTF8.GetBytes(($Config | ConvertTo-Json -Compress)), $true)
                        $lines[$name] = @{action='set-admin-pin';payload=[Convert]::ToBase64String($cipher)} | ConvertTo-Json -Compress
                    } finally { $rsa.Dispose() }
                } catch { $errors[$name]=$_.Exception.Message }
            }
            if ($lines.Count) {
                $sent = & $query @($lines.Keys) $Port '{"action":"status"}' '' $lines $AddressFile $ProfileFile $Admin $Count
                foreach ($name in $lines.Keys) {
                    try {
                        $reply = $sent.Results[$name] | ConvertFrom-Json -ErrorAction Stop
                        if (-not $reply.ok -or $reply.pinRevision -cne $Config.id) { throw 'PIN пока не подтверждён' }
                        $done += $name
                    } catch { $errors[$name]=$_.Exception.Message }
                }
            }
            return @{updated=$done.Count;total=$Names.Count;pending=@($Names | Where-Object { $done -notcontains $_ });errors=$errors}
        }).AddArgument($names).AddArgument($config).AddArgument($script:QueryScript.ToString()).AddArgument($script:NetPort).AddArgument($addressFile).AddArgument((Join-Path $script:Root 'cockpit-networks.json')).AddArgument($script:AdminComputer).AddArgument($count)
        $script:PinSyncJob = @{Ps=$worker;Async=$worker.BeginInvoke();Revision=$config.id}
    }
    catch {
        if ($worker) { $worker.Dispose() }
        $script:PinSyncSummary = @{ updated=0;total=0;error='Не удалось начать синхронизацию PIN. Повторим автоматически.' }
    }
}

# Default verifier is used only before the first local PIN change. Custom verifier lives outside update files.
function Test-LauncherPin([string]$Pin) {
    if ($Pin -notmatch '^[0-9]{4}$') { return $false }
    $salt = [Convert]::FromBase64String('hh+RIjdnG9R85uTFOqIdTw==')
    $expected = $null
    $configured = Get-LauncherPinConfig
    if ($configured) { $salt = [Convert]::FromBase64String([string]$configured.salt) }
    $derive = [System.Security.Cryptography.Rfc2898DeriveBytes]::new($Pin, $salt, 100000)
    try {
        $actual = $derive.GetBytes(32)
        $expected = [byte[]]@(0x4a,0xf7,0xd6,0x86,0x0f,0xbc,0x40,0x3e,0x63,0x6a,0x8f,0xf6,0xb7,0x6c,0xd2,0x23,0x15,0x85,0x91,0x4d,0x16,0xc7,0x81,0xbb,0x49,0xc6,0xd7,0xaf,0xb5,0x75,0x05,0xe3)
        if ($configured) { $expected = [Convert]::FromBase64String([string]$configured.hash) }
        $difference = 0
        for ($i = 0; $i -lt $actual.Length; $i++) { $difference = $difference -bor ($actual[$i] -bxor $expected[$i]) }
        return $difference -eq 0
    }
    finally { $derive.Dispose() }
}

function Test-Token($Request) {
    if (-not $script:Token -or [string]$Request.token -ne $script:Token -or (Get-Date) -gt $script:TokenUntil) { throw 'Войди в панель заново.' }
    $script:TokenUntil = (Get-Date).AddMinutes(30)
}

function Invoke-Request($Request) {
    if ($script:SystemManagementAvailable -and (Test-SystemBusy) -and $Request.action -in 'update','uwf','decide','reboot','shutdown') { throw 'Дождись завершения системной операции' }
    if ($script:CloseGameCmd -and $Request.action -in 'update','uwf','decide','reboot','shutdown') { throw 'Дождись закрытия игры.' }
    if ($script:CancelLaunchCmd -and $Request.action -in 'update', 'uwf', 'decide', 'reboot', 'shutdown') { throw 'Дождись отмены запуска игры.' }
    if ($script:RadminCmd -and $Request.action -in 'update', 'uwf', 'decide', 'reboot', 'shutdown') { throw 'Дождись открытия Radmin VPN.' }
    if ($script:LaunchGameCmd -and $Request.action -in 'update', 'uwf', 'decide', 'reboot', 'shutdown') { throw 'Дождись подтверждения запуска игры.' }
    if ($script:StartSessionCmd -and $Request.action -in 'update', 'uwf', 'decide', 'reboot', 'shutdown') {
        throw 'Дождись подтверждения начала сеанса.'
    }
    if ($script:SteamJob -and $Request.action -in 'update', 'uwf', 'decide', 'reboot', 'shutdown') {
        throw 'Идёт обновление игр Steam.'
    }
    switch ([string]$Request.action) {
        'status' {
            # Лаунчер сообщает, идёт ли сеанс: обновление по сети его дождётся
            if ($Request.PSObject.Properties['session']) {
                $script:LauncherBusy = [bool]$Request.session
                $script:LauncherSeen = Get-Date
                $script:LauncherReport = $Request
            }
            # Лаунчер применил громкость: больше её не передаём
            if ($script:VolumeCmd -and [string]$Request.volAck -eq $script:VolumeCmd.id) {
                $script:VolumeError = [string]$Request.volError
                $script:VolumeCmd = $null
            }
            if ($script:CloseGameCmd -and [string]$Request.closeGameAck -eq $script:CloseGameCmd.id) {
                $script:CloseGameError = [string]$Request.closeGameError
                $script:CloseGameCmd = $null
            }
            if ($script:EndSessionCmd -and [string]$Request.endSessionAck -eq $script:EndSessionCmd.id) {
                Complete-EndSession ([string]$Request.endSessionError)
            }
            if ($script:StartSessionCmd -and [string]$Request.startSessionAck -eq $script:StartSessionCmd.id) {
                $script:StartSessionCmd = $null
                $script:StartSessionError = [string]$Request.startSessionError
                Write-Log $(if ($script:StartSessionError) { $script:StartSessionError } else { 'Лаунчер подтвердил начало сеанса' })
            }
            elseif ($Request.session -and -not $Request.startSessionError) { $script:StartSessionError = '' }
            if ($script:CancelLaunchCmd -and [string]$Request.cancelLaunchAck -eq $script:CancelLaunchCmd.id) {
                $cancelledId = $script:CancelLaunchCmd.launchId
                $script:CancelLaunchError = [string]$Request.cancelLaunchError
                if (-not $script:CancelLaunchError -and $script:LaunchGameCmd.id -ceq $cancelledId) { $script:LaunchGameCmd = $null; $script:LaunchGameError = '' }
                $script:CancelLaunchCmd = $null
            }
            if ($script:RadminCmd -and [string]$Request.radminAck -eq $script:RadminCmd.id) {
                $script:RadminCmd = $null
                $script:RadminError = [string]$Request.radminError
                $script:RadminOpenedAt = $(if ($script:RadminError) { '' } else { (Get-Date).ToString('HH:mm:ss') })
            }
            if ($script:LaunchGameCmd -and [string]$Request.launchGameAck -eq $script:LaunchGameCmd.id) {
                $script:LaunchGameCmd = $null
                $script:LaunchGameError = [string]$Request.launchGameError
            }
            if ($script:MinimizeCmd -and [string]$Request.minimizeAck -eq $script:MinimizeCmd.id) {
                $script:MinimizeCmd = $null
                $script:MinimizeError = [string]$Request.minimizeError
                Write-Log $(if ($script:MinimizeError) { $script:MinimizeError } else { 'Лаунчер подтвердил состояние окна' })
            }
            elseif ($Request.launcherMinimized) { $script:MinimizeError = '' }
            $filter = $script:StatusFilter
            return @{ ok = $true; state = $script:State; message = $script:Message; updateOk = $script:UpdateOk; uwfNow = [bool]($filter -and $filter.CurrentEnabled); version = Get-InstalledVersion; volume = $script:VolumeCmd; endSession = $script:EndSessionCmd; minimizeLauncher = $script:MinimizeCmd
                maintenance = $(if($script:controlPending){Get-ControlPending})
                startSession = $script:StartSessionCmd
                closeGame = $script:CloseGameCmd
                cancelLaunch = $script:CancelLaunchCmd
                launchGame = $script:LaunchGameCmd
                openRadmin = $script:RadminCmd
                steamMaintenance = $(if ($script:SteamJob) { @{ id = $script:SteamJob.id; phase = $script:SteamJob.phase } } else { $null }) }
        }
        'overlay' { return $script:OverlayData }
        'record' {
            # Запись статистики от лаунчера: одна строка JSON на сеанс или игру
            $entry = [ordered]@{ computer = $env:COMPUTERNAME; kind = [string]$Request.kind; start = [string]$Request.start; minutes = [double]$Request.minutes }
            if ($Request.game) { $entry.game = [string]$Request.game }
            if ($null -ne $Request.wallMinutes) { $entry.wallMinutes = [double]$Request.wallMinutes }
            Add-StatLine ($entry | ConvertTo-Json -Compress)
            return @{ ok = $true }
        }
        'pin-status' {
            Test-Token $Request
            if ($env:COMPUTERNAME -ine 'SIMRACE-14') { throw 'Смена PIN доступна на SIMRACE-14.' }
            return @{ok=$true;sync=$script:PinSyncSummary}
        }
        'change-pin' {
            Test-Token $Request
            if ($env:COMPUTERNAME -ine 'SIMRACE-14' -or $script:AdminComputer -ine 'SIMRACE-14') { throw 'Смена PIN доступна на SIMRACE-14.' }
            if (-not (Test-LauncherPin ([string]$Request.currentPin))) { throw 'Неверный текущий PIN.' }
            $config = New-LauncherPinConfig ([string]$Request.newPin)
            Save-LauncherPinConfig $config
            $script:PinSyncNext = [datetime]::MinValue
            $script:PinSyncSummary = @{updated=0;total=0;pending=@();error='Начинается синхронизация'}
            Write-Log 'PIN администратора изменён. Синхронизация запланирована.'
            return @{ok=$true}
        }
        'auth-pin' {
            if (-not (Test-LauncherPin ([string]$Request.pin))) {
                return @{ ok = $false; error = 'Неверный PIN-код' }
            }
            $script:Token = [guid]::NewGuid().ToString('N')
            $script:TokenUntil = (Get-Date).AddMinutes(30)
            Write-Log 'Вход в панель по PIN'
            return @{ ok = $true; token = $script:Token }
        }
        'auth' {
            $allowed = $false
            try { $allowed = [SimraceAgentNative]::IsAdminPassword(([string]$Request.user).Trim(), [string]$Request.password) } catch { Write-Log "Ошибка проверки пароля: $_" }
            if (-not $allowed) {
                Write-Log "Неверный пароль: $($Request.user)"
                Start-Sleep -Seconds 1
                return @{ ok = $false; error = 'Неверный пароль или это не администратор' }
            }
            Write-Log "Вход в панель: $($Request.user)"
            $script:Token = [guid]::NewGuid().ToString('N')
            $script:TokenUntil = (Get-Date).AddMinutes(30)
            return @{ ok = $true; token = $script:Token }
        }
        'logout' {
            Test-Token $Request
            $script:Token = $null
            return @{ ok = $true }
        }
        'check' {
            Test-Token $Request
            $latest = ''
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                $latest = ([string](Invoke-WebRequest -Uri "$($script:RawUrl)/version.txt" -UseBasicParsing -TimeoutSec 6).Content).Trim()
            }
            catch { Write-Log "Версия на GitHub не получена: $_" }
            return @{ ok = $true; installed = Get-InstalledVersion; latest = $latest }
        }
        'update' {
            Test-Token $Request
            $filter = Get-UwfFilter
            if ($filter -and $filter.CurrentEnabled) {
                Set-Pending 'update'
                try { Set-Uwf $false }
                catch {
                    Set-Pending ''
                    throw
                }
                Restart-Pc
                return @{ ok = $true; reboot = $true }
            }
            Start-Update
            return @{ ok = $true; reboot = $false }
        }
        'uwf' {
            Test-Token $Request
            Set-Uwf ([bool]$Request.enable)
            Restart-Pc
            return @{ ok = $true; reboot = $true }
        }
        'reboot' {
            Test-Token $Request
            Restart-Pc
            return @{ ok = $true; reboot = $true }
        }
        'shutdown' {
            Test-Token $Request
            Write-Log 'Выключение'
            [void](Start-Process -FilePath 'shutdown.exe' -ArgumentList '/s /t 3 /f' -WindowStyle Hidden)
            return @{ ok = $true; reboot = $true }
        }
        'open' {
            Test-Token $Request
            $name = [string]$Request.file
            if ('UwfPanel.ps1', 'LauncherSettings.ps1', 'Fleet.ps1', 'Stats.ps1', 'taskmgr' -notcontains $name) { throw 'Неизвестное окно.' }
            $powershell = Join-Path $PSHOME 'powershell.exe'
            $command = if ($name -eq 'taskmgr') { "`"$(Join-Path $env:SystemRoot 'System32\Taskmgr.exe')`"" } else { "`"$powershell`" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$(Join-Path $script:Root $name)`"" }
            $code = [SimraceAgentNative]::StartOnConsole($command, $script:Root)
            if ($code -ne 0) { throw "Окно не открылось, код Windows $code." }
            Write-Log "Открыто окно: $name"
            return @{ ok = $true }
        }
        'decide' {
            # Вопрос после обновления: пароль не нужен, команда работает только в этот момент
            if ($script:State -ne 'await-decision') { throw 'Сейчас нечего подтверждать.' }
            $script:State = 'idle'
            $script:Message = ''
            if ([bool]$Request.lock -and (Get-UwfFilter)) {
                Set-Uwf $true
                Restart-Pc
                return @{ ok = $true; reboot = $true }
            }
            Restart-AgentIfChanged
            return @{ ok = $true; reboot = $false }
        }
        default { throw 'Неизвестная команда.' }
    }
}

# ---------- Запуск ----------

$script:SystemManagementAvailable=$false
try {
    . (Join-Path $script:Root 'SystemManagement.ps1')
    Initialize-SystemManagement
    $script:SystemManagementAvailable=$true
} catch { Write-Log "Системное управление недоступно: $($_.Exception.Message)" }

Write-Log "Служба запущена, версия $(Get-InstalledVersion)"

try { Set-PageFileOnZ }
catch { Write-Log "Ошибка настройки файла подкачки: $_" }
try { Set-OverlaySize }
catch { Write-Log "Ошибка настройки overlay: $_" }
try { Set-WakeOnLan }
catch { Write-Log "Ошибка настройки Wake-on-LAN: $_" }
try { if ((Get-Pending) -notlike 'steam-games*') { Set-SteamUpdateOnLaunch } }
catch { Write-Log "Ошибка настройки обновлений Steam: $_" }

try { Initialize-PinKey; $null = Get-LauncherPinConfig }
catch { Write-Log 'Не удалось прочитать настройку PIN. Доступен вход с паролем Windows.' }

# Сетевые команды из локальной сети
try {
    $script:Listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $script:NetPort)
    $script:Listener.Start()
}
catch {
    $script:Listener = $null
    Write-Log "Сетевые команды недоступны: $_"
}

# Продолжаем обновление, начатое до перезагрузки
try {
    $pending = Get-Pending
    if ($pending -in 'steam-games', 'steam-games-run', 'steam-games-ok', 'steam-games-error') {
        $filter = Get-UwfFilter
        if ($filter -and $filter.CurrentEnabled -and $filter.NextEnabled) {
            Set-Pending '' -RequireCommit
            $script:UpdateOk = $pending -eq 'steam-games-ok'
            $script:Message = $(if ($script:UpdateOk) { 'Проверка Steam завершена, UWF включён.' } else { 'Обновление Steam не завершилось. UWF включён, подробности в журнале.' })
            $script:SteamResult = $script:Message
        }
        elseif ($filter -and -not $filter.CurrentEnabled -and $pending -eq 'steam-games') {
            New-SteamJob 'prepare'
            $script:SteamJob.until = (Get-Date).AddMinutes(2)
            $script:Message = 'Подготовка Steam после перезагрузки.'
        }
        else {
            New-SteamJob 'closing'
            Stop-SteamJob 'Обслуживание прервано, возвращаем защиту.'
        }
    }
    if ($pending -eq 'maintain') {
        # Обслуживание из прежней версии: функцию убрали, защиту возвращаем
        Set-Pending ''
        $filter = Get-UwfFilter
        if ($filter -and -not $filter.CurrentEnabled) {
            Write-Log 'Прежнее обслуживание не закончено: включаю защиту обратно'
            try { Set-Uwf $true; $script:State = 'rebooting'; Restart-Pc } catch { Write-Log "Защита не включилась: $_" }
        }
    }
    if ($pending -eq 'remote-relock') {
        Set-Pending ''
        $filter = Get-UwfFilter
        if ($filter -and $filter.CurrentEnabled) {
            $script:UpdateOk = $false
            $script:Message = 'Обновление по сети не выполнено: защита UWF не выключилась.'
            Write-Log $script:Message
        }
        else {
            $script:RemoteUpdate = $true
            $script:RemoteRelock = $true
            Start-Update
        }
    }
    if ($pending -eq 'update') {
        Set-Pending ''
        $filter = Get-UwfFilter
        if ($filter -and $filter.CurrentEnabled) {
            $script:State = 'await-decision'
            $script:Message = 'Обновить не удалось: защита UWF не выключилась.'
            $script:UpdateOk = $false
        }
        else { Start-Update }
    }
}
catch { Write-Log "Ошибка продолжения обновления: $_" }

# Канал доступен только локально: сетевым подключениям запрещён, пользователи могут только отправлять команды
$security = New-Object System.IO.Pipes.PipeSecurity
$security.AddAccessRule((New-Object System.IO.Pipes.PipeAccessRule((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-2')), 'FullControl', 'Deny')))
$security.AddAccessRule((New-Object System.IO.Pipes.PipeAccessRule((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-18')), 'FullControl', 'Allow')))
$security.AddAccessRule((New-Object System.IO.Pipes.PipeAccessRule((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-545')), 'ReadWrite', 'Allow')))

$encoding = New-Object System.Text.UTF8Encoding($false)
while ($true) {
    $server = $null
    try {
        $server = New-Object System.IO.Pipes.NamedPipeServerStream($script:PipeName, [System.IO.Pipes.PipeDirection]::InOut, 1, [System.IO.Pipes.PipeTransmissionMode]::Byte, [System.IO.Pipes.PipeOptions]::Asynchronous, 4096, 4096, $security)
        $connection = $server.BeginWaitForConnection($null, $null)
        while (-not $connection.AsyncWaitHandle.WaitOne(1000)) { Update-AgentState }
        $server.EndWaitForConnection($connection)
        Update-AgentState

        $reader = New-Object System.IO.StreamReader($server, $encoding, $false, 4096, $true)
        $writer = New-Object System.IO.StreamWriter($server, $encoding, 4096, $true)
        $writer.AutoFlush = $true
        $line = Read-AgentLine $server 65536 3000
        $response = $null
        if ($line) {
            try { $response = Invoke-Request ($line | ConvertFrom-Json) }
            catch { $response = @{ ok = $false; error = $_.Exception.Message } }
        }
        if ($response) {
            if (-not $writer.WriteLineAsync(($response | ConvertTo-Json -Depth 8 -Compress)).Wait(3000)) { throw 'Истекло время записи ответа.' }
            # Do not let a local client which never reads its reply hold the service indefinitely.
            # The next client is accepted after this connection is disposed.
        }
    }
    catch {
        Write-Log "Ошибка канала: $_"
        Start-Sleep -Seconds 1
    }
    finally {
        if ($server) { $server.Dispose() }
    }
}
