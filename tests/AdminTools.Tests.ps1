#Requires -Version 5.1
# Synthetic state only: no real apps, network, passwords, reboots or services.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
function Assert($v,$m){if(-not $v){throw $m}}
function Throws([scriptblock]$f,$m){$thrown=$false;try{&$f|Out-Null}catch{$thrown=$true};Assert $thrown $m}
function Import-Functions($f,$names){
 $errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root $f),[ref]$null,[ref]$errors)
 if($errors){throw ($errors|Out-String)}
 foreach($fn in $ast.FindAll({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $names},$true)){Invoke-Expression ($fn.Extent.Text -replace '^function\s+','function script:')}
}
function Write-Log($s){}
Import-Functions 'SimraceLauncher.ps1' @('Update-RemoteLauncherMinimize','Open-AdminNetBird')
$Window=[pscustomobject]@{WindowState='Maximized'};$script:Session=@{marker='keep-game'};$script:ServiceMode=$false
$script:MinimizeAck='';$script:MinimizeError='';$script:Enters=0;$script:Exits=0;$script:FailRestore=$false
function Enter-ServiceMode {$script:Enters++;$script:ServiceMode=$true;$Window.WindowState='Minimized'}
function Exit-ServiceMode {$script:Exits++;if(-not $script:FailRestore){$script:ServiceMode=$false;$Window.WindowState='Maximized'}}
$min=[pscustomobject]@{id='min-1';expires=[string][datetime]::UtcNow.AddMinutes(1).Ticks;mode='minimize'}
Update-RemoteLauncherMinimize $min;Update-RemoteLauncherMinimize $min
Assert ($Window.WindowState -eq 'Minimized' -and $script:Enters -eq 1) 'Minimize duplicate or failed'
$restore=[pscustomobject]@{id='restore-1';expires=[string][datetime]::UtcNow.AddMinutes(1).Ticks;mode='restore'}
Update-RemoteLauncherMinimize $restore;Update-RemoteLauncherMinimize $restore
Assert ($Window.WindowState -eq 'Maximized' -and $script:Exits -eq 1 -and $script:Session.marker -eq 'keep-game') 'Restore changed session or duplicated'
$restore.id='expired';$restore.expires=[string][datetime]::UtcNow.AddSeconds(-1).Ticks;Update-RemoteLauncherMinimize $restore
Assert ($script:MinimizeAck -eq 'restore-1') 'Expired window command executed'
$restore.id='failure';$restore.expires=[string][datetime]::UtcNow.AddMinutes(1).Ticks;$Window.WindowState='Minimized';$script:FailRestore=$true
Update-RemoteLauncherMinimize $restore;Assert ([bool]$script:MinimizeError) 'Restore failure hidden'
$script:FailRestore=$false

Import-Functions 'Fleet.ps1' @('Update-LauncherWindowButton')
$BtnMinimizeLaunchers=[pscustomobject]@{Tag='';Content='';ToolTip=''}
$script:RowMap=@{a=[pscustomobject]@{Check=@{IsChecked=$true};Online=$true;LauncherMinimized=$true};b=[pscustomobject]@{Check=@{IsChecked=$false};Online=$true;LauncherMinimized=$false}}
Update-LauncherWindowButton;Assert ($BtnMinimizeLaunchers.Tag -eq 'restore-launcher') 'Desktop restore label'
$script:RowMap.b.Check.IsChecked=$true;Update-LauncherWindowButton;Assert ($BtnMinimizeLaunchers.Tag -eq 'minimize-launcher') 'Mixed selection action'
$script:RowMap.a.Check.IsChecked=$false;$script:RowMap.b.Check.IsChecked=$false;Update-LauncherWindowButton;Assert ($BtnMinimizeLaunchers.Tag -eq 'minimize-launcher') 'Empty selection action'

Import-Functions 'SimraceAgent.ps1' @('Invoke-NetRequest')
function Test-AdminSource($r){$script:Allowed}
function Get-Pending{''}
$script:LauncherReport=[pscustomobject]@{launcherMinimized=$true;supportsLauncherRestore=$true}
$script:LauncherSeen=Get-Date;$script:State='idle';$script:SteamJob=$null;$script:Allowed=$false;$script:MinimizeCmd=$null
$ip=[Net.IPAddress]::Loopback;$request=[pscustomobject]@{action='restore-launcher'}
Assert (-not (Invoke-NetRequest $request $ip).ok) 'Unauthorized restore accepted'
$script:Allowed=$true;Assert (Invoke-NetRequest $request $ip).ok 'Authorized restore rejected'
$id=$script:MinimizeCmd.id;Assert ($script:MinimizeCmd.mode -eq 'restore') 'Restore mode not queued'
$null=Invoke-NetRequest $request $ip;Assert ($script:MinimizeCmd.id -eq $id) 'Queued restore duplicated'
Assert (-not (Invoke-NetRequest ([pscustomobject]@{action='minimize-launcher'}) $ip).ok) 'Opposite command replaced pending restore'
$script:MinimizeCmd=$null;$script:LauncherSeen=(Get-Date).AddSeconds(-20);Assert (-not (Invoke-NetRequest $request $ip).ok) 'Stale launcher accepted'
$script:LauncherSeen=Get-Date;$script:LauncherReport.supportsLauncherRestore=$false;Assert (-not (Invoke-NetRequest $request $ip).ok) 'Old launcher accepted restore'

$testDir=Join-Path ([IO.Path]::GetTempPath()) ('simrace-admin-'+[guid]::NewGuid().ToString('N'));New-Item $testDir -ItemType Directory|Out-Null
$saved=@{};foreach($n in 'COMPUTERNAME','ProgramW6432','ProgramFiles','ProgramFiles(x86)','LOCALAPPDATA'){$saved[$n]=[Environment]::GetEnvironmentVariable($n)}
try{
 foreach($n in 'ProgramW6432','ProgramFiles','ProgramFiles(x86)','LOCALAPPDATA'){[Environment]::SetEnvironmentVariable($n,$testDir)}
 $env:COMPUTERNAME='SIMRACE-14';$TxtAdminNote=[pscustomobject]@{Text=''};$AdminPanel=[pscustomobject]@{Visibility='Collapsed'};$script:Calls=0;$script:UtilityFails=$false
 function Start-Utility($Utility,[switch]$ReportErrors){$script:Calls++;Assert ($Utility.Exe -like '*netbird-ui.exe' -and $ReportErrors) 'Wrong NetBird target';if($script:UtilityFails){throw 'Synthetic launch failure'}}
 Open-AdminNetBird;Assert ($script:Calls -eq 0 -and $TxtAdminNote.Text) 'Missing NetBird not reported'
 New-Item (Join-Path $testDir 'NetBird') -ItemType Directory|Out-Null;Set-Content (Join-Path $testDir 'NetBird/netbird-ui.exe') 'synthetic'
 Open-AdminNetBird;Assert ($script:Calls -eq 1 -and $script:ServiceMode) 'NetBird not started on desktop'
 $env:COMPUTERNAME='SIMRACE-TEST';Open-AdminNetBird;Assert ($script:Calls -eq 1) 'NetBird allowed away from PC14'
 $env:COMPUTERNAME='SIMRACE-14';$script:UtilityFails=$true;Open-AdminNetBird;Assert ($AdminPanel.Visibility -eq 'Visible' -and -not $script:ServiceMode) 'NetBird failure stranded launcher'
}finally{foreach($n in $saved.Keys){[Environment]::SetEnvironmentVariable($n,$saved[$n])};Remove-Item $testDir -Recurse -Force}
'PASS: window minimize/restore, duplicate/expired/failure/session preservation, desktop mixed selection, source auth and stale/old launcher, NetBird target/PC14/missing/failure'
