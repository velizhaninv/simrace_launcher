# Isolated scenario checks. No Windows services, registry, firewall or tasks are changed.
$ErrorActionPreference='Stop'
$env:ProgramData=[IO.Path]::GetTempPath()
$source=Join-Path (Split-Path $PSScriptRoot -Parent) 'WindowsUpdateLock.ps1'
$tokens=$null; $parseErrors=$null
[void][System.Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$parseErrors)
if ($parseErrors.Count) { throw ($parseErrors -join "`n") }
. $source
$script:testBase=Join-Path ([IO.Path]::GetTempPath()) ('wulock-tests-'+[guid]::NewGuid())
$env:windir='C:\Windows'
$env:COMPUTERNAME='TEST-PC'
$script:passed=0
function Reset-Fixture {
    $script:Root=Join-Path $script:testBase ([guid]::NewGuid().ToString())
    New-Item -ItemType Directory -Path $script:Root -Force | Out-Null
    $script:reg=@{}; $script:rules=@{}; $script:task=$null
    $script:serviceStart=3; $script:serviceState='Stopped'
    $script:firewallOn=$true; $script:uwfPresent=$false
    $script:uwfEnabled=$false; $script:uwfUnknown=$false; $script:pending=$false
    $script:startedSettings=$false; $script:denyService=$false
}
function Assert($Condition,$Message) { if (-not $Condition) { throw $Message } }
function Check($Name,$Body) {
    Reset-Fixture
    & $Body
    $script:passed++
    Write-Output "PASS: $Name"
}
function Get-RegValue($Path,$Name) {
    if ($Path -like '*Services\wuauserv' -and $Name -eq 'Start') {
        return [pscustomobject]@{Path=$Path; Name=$Name; Exists=$true; Value=$script:serviceStart; Kind='DWord'}
    }
    if ($script:reg.ContainsKey("$Path|$Name")) { return $script:reg["$Path|$Name"] }
    return [pscustomobject]@{Path=$Path;Name=$Name;Exists=$false;Value=$null;Kind=$null}
}
function Set-RegValue($Row) {
    $script:reg["$($Row.Path)|$($Row.Name)"]=[pscustomobject]@{Path=$Row.Path;Name=$Row.Name;Value=$Row.Value;Kind=$Row.Kind;Exists=$true}
}
function Restore-RegValue($Row) {
    if ($Row.Exists) { Set-RegValue $Row } else { $script:reg.Remove("$($Row.Path)|$($Row.Name)") }
}
function Test-Path {
    param([string]$Path,[string]$LiteralPath)
    $p=if ($LiteralPath) {$LiteralPath} else {$Path}
    if ($p -like '*\uwfmgr.exe') { return $script:uwfPresent }
    if ($p -like 'HKLM:*') { return $script:pending }
    Microsoft.PowerShell.Management\Test-Path -LiteralPath $p
}
function Get-CimInstance {
    param($Namespace,$ClassName,$OperationTimeoutSec)
    if ($script:uwfUnknown) { throw 'WMI unavailable' }
    [pscustomobject]@{CurrentEnabled=$script:uwfEnabled;NextEnabled=$false}
}
function Get-Service {
    param($Name)
    $svc=[pscustomobject]@{Status=$script:serviceState}
    $svc | Add-Member -MemberType ScriptMethod -Name WaitForStatus -Value {param($Desired,$Timeout); if($script:serviceState -ne $Desired){throw 'Service did not stop'}}
    $svc
}
function Set-Service {param($Name,$StartupType); if($script:denyService){throw 'Access denied'}; $script:serviceStart=if($StartupType -eq 'Disabled'){4}elseif($StartupType -eq 'Automatic'){2}else{3}}
function Stop-Service {param($Name,[switch]$Force); $script:serviceState='Stopped'}
function Start-Service {param($Name); $script:serviceState='Running'}
function Get-NetFirewallRule {param($Name,$PolicyStore,$ErrorAction); if($script:rules.ContainsKey($Name)){$script:rules[$Name]}}
function New-NetFirewallRule {
    param($Name,$DisplayName,$Group,$Direction,$Action,$Profile,$Enabled,$Program,$Service)
    $script:rules[$Name]=[pscustomobject]@{Name=$Name;Enabled=$Enabled;Action=$Action;Service=$Service;Program=$Program;Direction=$Direction}
}
function Set-NetFirewallRule {param($Name,$Enabled,$Direction,$Action,$Profile);$script:rules[$Name].Enabled=$Enabled;$script:rules[$Name].Action=$Action}
function Remove-NetFirewallRule {param([Parameter(ValueFromPipeline)]$Rule);process{$script:rules.Remove($Rule.Name)}}
function Get-NetFirewallProfile {param($PolicyStore); [pscustomobject]@{Enabled=$script:firewallOn}}
function Get-ScheduledTask {param($TaskName,$TaskPath,$ErrorAction);$script:task}
function Disable-ScheduledTask {param($TaskName,$TaskPath);$script:task.State='Disabled'}
function Unregister-ScheduledTask {param($TaskName,$TaskPath,$Confirm);$script:task=$null}
function Install-Guard {
 $action=[pscustomobject]@{Execute="$env:windir\System32\WindowsPowerShell\v1.0\powershell.exe";Arguments="-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$(Join-Path $script:Root 'WindowsUpdateLock.ps1')`" -Mode Enforce"}
 $script:task=[pscustomobject]@{State='Ready';Actions=@($action);Principal=@{UserId='SYSTEM';RunLevel='Highest'};Triggers=@(@{CimClass=@{CimClassName='MSFT_TaskBootTrigger'}},@{CimClass=@{CimClassName='MSFT_TaskTimeTrigger'};Repetition=@{Interval='PT1M'}})}
}
function Get-NetFirewallServiceFilter {param([Parameter(ValueFromPipeline)]$Rule);process{[pscustomobject]@{Service=$Rule.Service}}}
function Get-NetFirewallApplicationFilter {param([Parameter(ValueFromPipeline)]$Rule);process{[pscustomobject]@{Program=$Rule.Program}}}

function Start-Process {param($FilePath);$script:startedSettings=($FilePath -eq 'ms-settings:windowsupdate')}
function Assert-NoPendingUpdate {if($script:pending){throw 'Pending update'}}

try {
    Check 'All update categories have a WSUS route and auto updates are disabled' {
        $p=@(Get-LockPolicies)
        Assert (@($p | Where-Object {$_.Name -like 'SetPolicyDrivenUpdateSourceFor*' -and $_.Value -eq 1}).Count -eq 4) 'Missing category routing'
        Assert (($p | Where-Object Name -eq NoAutoUpdate).Value -eq 1) 'Automatic updates not disabled'
        Assert (($p | Where-Object Name -eq UseUpdateClassPolicySource).Path -like '*\AU') 'Wrong scan source gate path'
    }
    Check 'Snapshot survives repeated runs without losing original values' {
        Set-RegValue ([pscustomobject]@{Path=$script:WU;Name='WUServer';Value='https://original.test';Kind='String'})
        Save-Baseline
        Set-UpdateLock
        Save-Baseline
        $base=Import-Clixml (Join-Path $script:Root 'baseline.clixml')
        Assert (($base.Registry | Where-Object Name -eq WUServer).Value -eq 'https://original.test') 'Backup overwritten'
    }
    Check 'Install configures policies, service, firewall and guard' {
        Disable-Updates
        Assert (@(Get-LockIssues -IncludeTask).Count -eq 0) 'Incomplete configuration'
        Assert ($script:serviceStart -eq 4 -and $script:rules.Count -eq 2) 'Service/firewall not configured'
    }
    Check 'Already running update service is stopped' {
        $script:serviceState='Running'
        Disable-Updates
        Assert ($script:serviceState -eq 'Stopped') 'Service not stopped'
    }
    Check 'Repeated disable is idempotent and preserves the baseline' {
        Disable-Updates
        $before=[IO.File]::ReadAllText((Join-Path $script:Root 'baseline.clixml'))
        Disable-Updates
        Assert ($before -eq [IO.File]::ReadAllText((Join-Path $script:Root 'baseline.clixml'))) 'Baseline changed'
    }
    Check 'Policy drift is detected and enforcement repairs it' {
        Disable-Updates
        $script:reg.Remove("$script:WU\AU|NoAutoUpdate")
        Assert (@(Get-LockIssues).Count -gt 0) 'Drift missed'
        Set-UpdateLock
        Assert (@(Get-LockIssues -IncludeTask).Count -eq 0) 'Drift not repaired'
    }
    Check 'Disabled firewall produces failure, never a success message' {
        $script:firewallOn=$false
        $failed=$false; try {Disable-Updates} catch {$failed=$true}
        Assert $failed 'Incomplete install accepted'
    }
    Check 'Denied service change produces failure, and backup remains recoverable' {
        $script:denyService=$true
        $failed=$false;try {Disable-Updates} catch {$failed=$true}
        Assert $failed 'Denied service operation accepted'
        Assert (Test-Path (Join-Path $script:Root 'baseline.clixml')) 'Backup lost'
    }
    Check 'Enable removes the guard/firewall, restores policies and retains manual-only updates' {
        Set-RegValue ([pscustomobject]@{Path=$script:WU;Name='DisableDualScan';Value=0;Kind='DWord'})
        Disable-Updates
        Enable-Updates
        Assert ($script:rules.Count -eq 0 -and $null -eq $script:task) 'Guard/firewall left behind'
        Assert (-not (Test-Path (Join-Path $script:Root 'enabled.flag'))) 'Guard flag left behind'
        Assert ((Get-RegValue $script:WU 'DisableDualScan').Value -eq 0) 'Original value not restored'
        Assert (-not (Get-RegValue $script:WU 'WUServer').Exists) 'New policy not removed'
        Assert ((Get-RegValue "$script:WU\AU" 'NoAutoUpdate').Value -eq 1) 'Automatic updates were enabled'
        Assert ($script:serviceStart -eq 3 -and $script:serviceState -eq 'Running' -and $script:startedSettings) 'Manual updating unavailable'
    }
    Check 'Enable without baseline refuses to change policies or service' {
        $failed=$false;try {Enable-Updates} catch {$failed=$true}
        Assert ($failed -and $script:reg.Count -eq 0 -and $script:serviceStart -eq 3) 'Unsafe restore'
    }
    Check 'Enabled UWF rejects install before taking a snapshot or changing Windows' {
        $script:uwfPresent=$true;$script:uwfEnabled=$true
        $failed=$false;try {Disable-Updates} catch {$failed=$true}
        Assert ($failed -and $script:reg.Count -eq 0 -and -not (Test-Path (Join-Path $script:Root 'baseline.clixml'))) 'UWF not respected'
    }
    Check 'Unknown UWF state fails closed' {
        $script:uwfPresent=$true;$script:uwfUnknown=$true
        $failed=$false;try {Disable-Updates} catch {$failed=$true}
        Assert ($failed -and $script:reg.Count -eq 0) 'Unknown state accepted'
    }
    Check 'Pending update blocks installation before mutation' {
        $script:pending=$true
        $failed=$false;try {Disable-Updates} catch {$failed=$true}
        Assert ($failed -and $script:reg.Count -eq 0 -and $null -eq $script:task) 'Pending update ignored'
    }
    Check 'Noninteractive restore does not open Settings' {
        $NoUi=$true
        Disable-Updates
        Enable-Updates
        Assert (-not $script:startedSettings) 'Agent mode opened a settings window'
        Assert ((Get-UpdateLockReport).state -eq 'off') 'Manual mode not reported as off'
    }
    Check 'Wrong guard executable is never reported as fully protected' {
        Disable-Updates
        $script:task.Actions[0].Execute='C:\wrong.exe'
        Assert (@(Get-LockIssues -IncludeTask).Count -gt 0) 'Wrong guard action accepted'
    }
    Check 'Wrong firewall service binding is detected' {
        Disable-Updates
        $script:rules['SIMRACE-WULock-wuauserv'].Service='WrongService'
        Assert (@(Get-LockIssues -IncludeTask).Count -gt 0) 'Wrong firewall binding accepted'
    }
    Write-Output "RESULT: $script:passed simulated checks passed; PowerShell parse passed. Windows integration remains untested."
} finally {
    Remove-Item -LiteralPath $script:testBase -Recurse -Force -ErrorAction SilentlyContinue
}
