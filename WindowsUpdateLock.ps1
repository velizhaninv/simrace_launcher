#requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Disable','Enable','Status','Enforce')][string]$Mode = 'Status',
    [switch]$Interactive,
    [switch]$AsObject,
    [switch]$NoUi
)
$ErrorActionPreference = 'Stop'
$script:Root = Join-Path $env:ProgramData 'SIMRACE-WindowsUpdateLock'
$script:TaskName = 'SIMRACE-WindowsUpdateLock'
$script:WU = 'SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'

function Get-OwnUpdateTask {
    try { return Get-ScheduledTask -TaskName $script:TaskName -TaskPath '\' -ErrorAction Stop }
    catch { if($_.CategoryInfo.Category -eq 'ObjectNotFound'){return $null};throw }
}
function Get-OwnUpdateRule([string]$Name,[switch]$Active) {
    try {
        if($Active){return Get-NetFirewallRule -PolicyStore ActiveStore -Name $Name -ErrorAction Stop}
        return Get-NetFirewallRule -Name $Name -ErrorAction Stop
    }catch{if($_.CategoryInfo.Category -eq 'ObjectNotFound'){return $null};throw}
}
function Get-LockPolicies {
    $list = @(
        @("$script:WU\AU", 'NoAutoUpdate', 1),
        @("$script:WU\AU", 'UseWUServer', 1),
        @("$script:WU\AU", 'UseUpdateClassPolicySource', 1),
        @($script:WU, 'DoNotConnectToWindowsUpdateInternetLocations', 1),
        @($script:WU, 'DisableWindowsUpdateAccess', 1),
        @($script:WU, 'SetDisableUXWUAccess', 1),
        @($script:WU, 'DisableDualScan', 1),
        @($script:WU, 'ExcludeWUDriversInQualityUpdate', 1)
    )
    foreach ($row in $list) { [pscustomobject]@{Path=$row[0]; Name=$row[1]; Value=$row[2]; Kind='DWord'} }
    foreach ($category in 'Driver','Feature','Quality','Other') {
        [pscustomobject]@{Path=$script:WU; Name="SetPolicyDrivenUpdateSourceFor${category}Updates"; Value=1; Kind='DWord'}
    }
    foreach ($name in 'WUServer','WUStatusServer','UpdateServiceUrlAlternate') {
        [pscustomobject]@{Path=$script:WU; Name=$name; Value='http://127.0.0.1:9'; Kind='String'}
    }
}
function Get-RegValue($Path, $Name) {
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Path)
    try {
        if ($key -and $key.GetValueNames() -contains $Name) {
            return [pscustomobject]@{Path=$Path; Name=$Name; Exists=$true; Value=$key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames'); Kind=$key.GetValueKind($Name).ToString()}
        }
        return [pscustomobject]@{Path=$Path; Name=$Name; Exists=$false; Value=$null; Kind=$null}
    } finally { if ($key) { $key.Dispose() } }
}
function Set-RegValue($Row) {
    $key = [Microsoft.Win32.Registry]::LocalMachine.CreateSubKey($Row.Path)
    try { $key.SetValue($Row.Name, $Row.Value, [Microsoft.Win32.RegistryValueKind]$Row.Kind) }
    finally { $key.Dispose() }
}
function Restore-RegValue($Row) {
    if ($Row.Exists) { Set-RegValue $Row; return }
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($Row.Path, $true)
    try { if ($key) { $key.DeleteValue($Row.Name, $false) } }
    finally { if ($key) { $key.Dispose() } }
}
function Assert-UwfOff {
    if (-not (Test-Path "$env:windir\System32\uwfmgr.exe")) { return }
    try { $filter = Get-CimInstance -Namespace 'root\standardcimv2\embedded' -ClassName UWF_Filter -OperationTimeoutSec 5 }
    catch { throw 'Cannot read UWF state. No changes made. Check UWF manually and retry.' }
    if (-not $filter) { throw 'UWF state is unknown. No changes made.' }
    if ($filter.CurrentEnabled) { throw 'UWF is ON in the current session. Disable it, REBOOT, then retry.' }
}
function Assert-NoPendingUpdate {
    foreach ($path in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')) {
        if (Test-Path $path) { throw 'An update/reboot is pending. Finish or recover that update before installing the lock.' }
    }
    # A previous successful install already disabled this service; do not activate COM then.
    if ((Get-RegValue 'SYSTEM\CurrentControlSet\Services\wuauserv' 'Start').Value -eq 4) { return }
    $installer = New-Object -ComObject Microsoft.Update.Installer
    try { if ($installer.IsBusy) { throw 'Windows Update is installing updates now. Finish the installation first.' } }
    finally { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($installer) }
}
function Protect-Directory {
    $owner=(Get-Acl -LiteralPath $script:Root).GetOwner([Security.Principal.SecurityIdentifier]).Value
    if($owner -notin 'S-1-5-18','S-1-5-32-544'){throw 'Installation directory has an untrusted owner. Baseline not accepted.'}
    if ((Get-Item -LiteralPath $script:Root).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Refusing a redirected installation directory.' }
    foreach ($item in @(Get-Item -LiteralPath $script:Root) + @(Get-ChildItem -LiteralPath $script:Root -Force -Recurse)) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Refusing a redirected installation file.' }
        if((Get-Acl -LiteralPath $item.FullName).GetOwner([Security.Principal.SecurityIdentifier]).Value -notin 'S-1-5-18','S-1-5-32-544'){throw 'Untrusted installation file owner.'}
        $acl = if ($item.PSIsContainer) { New-Object Security.AccessControl.DirectorySecurity } else { New-Object Security.AccessControl.FileSecurity }
        $acl.SetAccessRuleProtection($true, $false)
        $owner = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')
        $acl.SetOwner($owner)
        foreach ($sid in 'S-1-5-18','S-1-5-32-544') {
            $identity = New-Object Security.Principal.SecurityIdentifier($sid)
            if ($item.PSIsContainer) {
                $rule = New-Object Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
            } else {
                $rule = New-Object Security.AccessControl.FileSystemAccessRule($identity, 'FullControl', 'Allow')
            }
            $acl.AddAccessRule($rule)
        }
        Set-Acl -LiteralPath $item.FullName -AclObject $acl
    }
}
function Save-Baseline {
    $path = Join-Path $script:Root 'baseline.clixml'
    if (Test-Path $path) { return }
    $rows = @(foreach ($p in Get-LockPolicies) { Get-RegValue $p.Path $p.Name })
    $baseline = [pscustomobject]@{
        Version=1; Computer=$env:COMPUTERNAME; Created=(Get-Date).ToString('o'); Registry=$rows
        ServiceStart=(Get-RegValue 'SYSTEM\CurrentControlSet\Services\wuauserv' 'Start')
    }
    $baseline | Export-Clixml -LiteralPath "$path.tmp"
    Move-Item -LiteralPath "$path.tmp" -Destination $path
}
function Set-UpdateLock {
    foreach ($p in Get-LockPolicies) { Set-RegValue $p }
    Set-Service -Name wuauserv -StartupType Disabled
    $svc = Get-Service -Name wuauserv
    if ($svc.Status -ne 'Stopped') {
        Stop-Service -Name wuauserv -Force
        (Get-Service wuauserv).WaitForStatus('Stopped', [TimeSpan]::FromSeconds(15))
    }
    foreach ($service in 'wuauserv','UsoSvc') {
        $name = "SIMRACE-WULock-$service"
        if (-not (Get-OwnUpdateRule $name)) {
            New-NetFirewallRule -Name $name -DisplayName "SIMRACE: block Windows Update ($service)" -Group 'SIMRACE Windows Update Lock' -Direction Outbound -Action Block -Profile Any -Enabled True -Program "$env:windir\System32\svchost.exe" -Service $service | Out-Null
        } else {
            Set-NetFirewallRule -Name $name -Enabled True -Direction Outbound -Action Block -Profile Any | Out-Null
        }
    }
}
function Get-LockIssues([switch]$IncludeTask) {
    foreach ($p in Get-LockPolicies) {
        $actual = Get-RegValue $p.Path $p.Name
        if (-not $actual.Exists -or $actual.Value -ne $p.Value -or $actual.Kind -ne $p.Kind) { "Policy mismatch: $($p.Name)" }
    }
    if ((Get-RegValue 'SYSTEM\CurrentControlSet\Services\wuauserv' 'Start').Value -ne 4) { 'Windows Update service is not disabled.' }
    if ((Get-Service wuauserv).Status -ne 'Stopped') { 'Windows Update service is still running.' }
    foreach ($service in 'wuauserv','UsoSvc') {
        $rule = Get-OwnUpdateRule "SIMRACE-WULock-$service" -Active
        if (-not $rule -or $rule.Enabled.ToString() -ne 'True' -or $rule.Action.ToString() -ne 'Block') { "Firewall block missing: $service" }
        elseif ($rule.Direction.ToString() -ne 'Outbound' -or ($rule | Get-NetFirewallServiceFilter).Service -ne $service -or [Environment]::ExpandEnvironmentVariables([string]($rule | Get-NetFirewallApplicationFilter).Program) -ine "$env:windir\System32\svchost.exe") { "Firewall binding mismatch: $service" }

    }
    if (@(Get-NetFirewallProfile -PolicyStore ActiveStore | Where-Object { -not $_.Enabled }).Count) { 'A firewall profile is disabled: network blocking is not fully active.' }
    if (-not (Test-Path (Join-Path $script:Root 'enabled.flag'))) { 'Background guard is not armed.' }
    if ($IncludeTask) {
        $task = Get-OwnUpdateTask
        if (-not $task -or $task.State.ToString() -eq 'Disabled') { 'Background guard task is missing or disabled.' }
        elseif (@($task.Actions).Count -ne 1 -or $task.Actions[0].Execute -ine "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe" -or $task.Actions[0].Arguments -cne "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$(Join-Path $script:Root 'WindowsUpdateLock.ps1')`" -Mode Enforce" -or $task.Principal.UserId -notin 'SYSTEM','S-1-5-18' -or $task.Principal.RunLevel.ToString() -ne 'Highest') { 'Background guard action or principal is incorrect.' }
        elseif (-not @($task.Triggers | Where-Object {$_.CimClass.CimClassName -eq 'MSFT_TaskBootTrigger'}).Count -or -not @($task.Triggers|Where-Object {$_.Repetition.Interval -eq 'PT1M'}).Count) { 'Background guard startup/minute triggers are incorrect.' }

    }
}
function Install-Guard {
    $target = Join-Path $script:Root 'WindowsUpdateLock.ps1'
    if ([IO.Path]::GetFullPath($PSCommandPath) -ne [IO.Path]::GetFullPath($target)) { Copy-Item -LiteralPath $PSCommandPath -Destination $target -Force }
    Protect-Directory
    $shell = "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe"
    $action = New-ScheduledTaskAction -Execute $shell -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$target`" -Mode Enforce"
    $triggers = @((New-ScheduledTaskTrigger -AtStartup), (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)))
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $script:TaskName -TaskPath '\' -Action $action -Trigger $triggers -Principal $principal -Settings $settings -Force | Out-Null
}
function Disable-Updates {
    Assert-UwfOff
    Assert-NoPendingUpdate
    if (-not (Test-Path (Join-Path $script:Root 'baseline.clixml'))) {
        if (Get-OwnUpdateTask) { throw 'Task name is already in use without a baseline. No settings changed.' }
        foreach ($service in 'wuauserv','UsoSvc') {
            if (Get-OwnUpdateRule "SIMRACE-WULock-$service") { throw 'Firewall rule name is already in use without a baseline. No settings changed.' }
        }
    }
    Save-Baseline
    # Arm first: even if installation partially fails, Enable can always restore the baseline.
    New-Item -ItemType File -Path (Join-Path $script:Root 'enabled.flag') -Force | Out-Null
    Install-Guard
    Set-UpdateLock
    $issues = @(Get-LockIssues -IncludeTask)
    if ($issues.Count) { throw ('Lock is INCOMPLETE. ' + ($issues -join ' ') + ' Use Enable to restore or fix the reported issue and run Disable again.') }
    Write-Host 'LOCK INSTALLED AND CONFIGURATION VERIFIED. Reboot, then run Status.' -ForegroundColor Green
    Write-Host 'To update manually: run Enable first; it will open Windows Update settings.'
}
function Enable-Updates {
    Assert-UwfOff
    $path = Join-Path $script:Root 'baseline.clixml'
    if (-not (Test-Path $path)) { throw 'No baseline found on this PC. Nothing was restored.' }
    $base = Import-Clixml -LiteralPath $path
    if ($base.Version -ne 1 -or $base.Computer -ne $env:COMPUTERNAME) { throw 'Invalid baseline or backup from another PC.' }
    # Caller holds the same file lock as Enforce: no guard can reapply settings during restore.
    Remove-Item -LiteralPath (Join-Path $script:Root 'enabled.flag') -Force -ErrorAction SilentlyContinue
    if (Get-OwnUpdateTask) {
        Disable-ScheduledTask -TaskName $script:TaskName -TaskPath '\' | Out-Null
        Unregister-ScheduledTask -TaskName $script:TaskName -TaskPath '\' -Confirm:$false
    }
    foreach ($service in 'wuauserv','UsoSvc') {
        Get-OwnUpdateRule "SIMRACE-WULock-$service" | Remove-NetFirewallRule
    }
    foreach ($p in $base.Registry) { Restore-RegValue $p }
    # This setting stays manual-only when the hard lock is removed.
    Set-RegValue ([pscustomobject]@{Path="$script:WU\AU"; Name='NoAutoUpdate'; Value=1; Kind='DWord'})
    $start = [int]$base.ServiceStart.Value
    # Do not restore an already-disabled service when the user explicitly asks for manual updates.
    $startup = if ($start -eq 2) { 'Automatic' } else { 'Manual' }
    Set-Service wuauserv -StartupType $startup
    Start-Service wuauserv
    if ((Get-Service wuauserv).Status -ne 'Running') { throw 'Could not start Windows Update service.' }
    foreach ($p in $base.Registry | Where-Object { $_.Name -ne 'NoAutoUpdate' }) {
        $actual = Get-RegValue $p.Path $p.Name
        if ($actual.Exists -ne $p.Exists -or ($p.Exists -and ($actual.Value -ne $p.Value -or $actual.Kind -ne $p.Kind))) { throw "Restore verification failed: $($p.Name)" }
    }
    Write-Host 'HARD LOCK REMOVED. Automatic updates remain OFF (NoAutoUpdate=1).' -ForegroundColor Green
    Write-Host 'Manual updates are available in Settings. Prior external policies, if any, still apply.'
    if (-not $NoUi) { Start-Process 'ms-settings:windowsupdate' }
}
function Show-Status {
    $issues = @(Get-LockIssues -IncludeTask)
    if ($issues.Count) {
        Write-Host 'HARD LOCK IS NOT FULLY ACTIVE:' -ForegroundColor Yellow
        $issues | ForEach-Object { Write-Host " - $_" }
        return $false
    }
    Write-Host 'HARD LOCK: CONFIGURATION OK (policies, stopped/disabled service, firewall, guard).' -ForegroundColor Green
    $last = Get-ScheduledTaskInfo -TaskName $script:TaskName -TaskPath '\'
    Write-Host "Last guard run: $($last.LastRunTime); result: $($last.LastTaskResult)"
    Write-Host 'This is a configuration check, not a network traffic audit.'
    return $true
}

function Get-UpdateLockReport {
    try {
        $issues = @(Get-LockIssues -IncludeTask)
        $owned = (Test-Path (Join-Path $script:Root 'enabled.flag')) -or [bool](Get-OwnUpdateTask)
        foreach ($service in 'wuauserv','UsoSvc') { if (Get-OwnUpdateRule "SIMRACE-WULock-$service") { $owned = $true } }
        $state = $(if (-not $issues.Count) { 'on' } elseif ($owned) { 'partial' } else { 'off' })
        return @{state=$state;observedAt=[datetime]::UtcNow.ToString('o');issues=$issues;manualOnly=((Get-RegValue "$script:WU\AU" 'NoAutoUpdate').Value -eq 1)}
    }
    catch { return @{state='unknown';observedAt=[datetime]::UtcNow.ToString('o');issues=@($_.Exception.Message);manualOnly=$null} }
}

function Invoke-UpdateLockOperation([string]$Operation) {
    if ($Operation -notin 'Disable','Enable','Status','Enforce') { throw 'Unknown Windows Update operation.' }
    if ($env:OS -ne 'Windows_NT') { throw 'Run this script on Windows 10/11.' }
    if ($Operation -eq 'Status') { return (Get-UpdateLockReport) }
    $handle = $null
    try {
        $edition = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').EditionID
        if ($edition -match '^Core') { throw 'Windows Home is not supported.' }
        if (-not (Test-Path $script:Root)) { New-Item -ItemType Directory -Path $script:Root -Force | Out-Null }
        Protect-Directory
        for ($attempt=0; $attempt -lt 20; $attempt++) {
            try { $handle = [IO.File]::Open((Join-Path $script:Root 'operation.lock'), 'OpenOrCreate', 'ReadWrite', 'None'); break }
            catch [IO.IOException] { Start-Sleep -Milliseconds 500 }
        }
        if (-not $handle) { throw 'Another update lock operation is running.' }
        switch ($Operation) {
            Disable { Disable-Updates }
            Enable { Enable-Updates }
            Enforce { if (Test-Path (Join-Path $script:Root 'enabled.flag')) { Set-UpdateLock } }
        }
        $report = Get-UpdateLockReport
        if ($Operation -in 'Disable','Enforce' -and (Test-Path (Join-Path $script:Root 'enabled.flag')) -and $report.state -ne 'on') { throw ('Configuration incomplete: ' + ($report.issues -join '; ')) }
        if ($Operation -eq 'Enable' -and ($report.state -ne 'off' -or -not $report.manualOnly)) { throw 'Manual-mode verification failed.' }
        return $report
    }
    finally { if ($handle) { $handle.Dispose() } }
}

# Dot-sourcing only defines functions; the agent runs these in its isolated worker.
if ($MyInvocation.InvocationName -eq '.') { return }
if ($env:OS -ne 'Windows_NT') { throw 'Run this script on Windows 10/11.' }
if (-not [Environment]::Is64BitProcess -and [Environment]::Is64BitOperatingSystem) { throw 'Use 64-bit Windows PowerShell.' }
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    if ($NoUi -or $AsObject -or $Mode -eq 'Enforce') { throw 'Administrator rights are required.' }
    $extra = $(if ($Interactive) { ' -Interactive' } else { '' })
    $child = Start-Process "$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe" -Verb RunAs -Wait -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Mode $Mode$extra"
    exit $child.ExitCode
}
$code=0
try {
    $result=Invoke-UpdateLockOperation $Mode
    if ($AsObject) { return $result }
    $result | ConvertTo-Json -Depth 6 | Write-Host
    if ($Mode -eq 'Status' -and $result.state -ne 'on') { $code=2 }
}
catch { $code=1; if ($AsObject) { throw }; Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red }
finally { if ($Interactive) { [void](Read-Host 'Press Enter to close') } }
exit $code
