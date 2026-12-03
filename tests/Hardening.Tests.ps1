#Requires -Version 5.1
# Regression fixtures for audit findings. No real Windows, Steam, UWF or cockpit actions.
$ErrorActionPreference='Stop';$root=Split-Path $PSScriptRoot -Parent
function Assert($Value,$Message){if(-not $Value){throw $Message}}
function Import-Functions($File,$Names){
 $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root $File),[ref]$null,[ref]$null)
 foreach($fn in $ast.FindAll({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $Names},$true)){Invoke-Expression ($fn.Extent.Text -replace '^function\s+','function script:')}
}
function Write-Log($m){}
Import-Functions 'SimraceAgent.ps1' @('Invoke-NetRequest','Get-BusyReason','Update-WaitingUpdate','Get-ReportPercent','Get-SessionReport')
function Test-AdminSource($r){$script:Allowed}
function Get-Pending{''}
function Get-UwfFilter{@{CurrentEnabled=$false;NextEnabled=$false}}
function Restart-Pc{$script:Reboots++}
$script:State='idle';$script:Allowed=$false;$script:CloseGameCmd=$null;$script:CancelLaunchCmd=$null;$script:RadminCmd=$null;$script:LaunchGameCmd=$null;$script:StartSessionCmd=$null;$script:EndSessionCmd=$null;$script:SteamJob=$null
Assert (-not (Invoke-NetRequest ([pscustomobject]@{action='update';force=$true}) ([Net.IPAddress]::Loopback)).ok) 'Unauthenticated source can force update'
$script:State='waiting-idle';$script:WaitAction='reboot';$script:ForceUpdate=$false;$script:IdleNext=[datetime]::MinValue;$script:LauncherBusy=$true;$script:LauncherSeen=(Get-Date).AddSeconds(-30);$script:Reboots=0;$script:WaitTitles=@{reboot='Reboot'}
Update-WaitingUpdate;Assert ($script:Reboots -eq 0) 'Stale active session was treated as idle'
$script:LauncherReport=[pscustomobject]@{volSystem='<img src=x onerror=alert(1)>';volGame=150;volMumble='NaN'};$script:LauncherSeen=Get-Date
$r=Get-SessionReport;Assert ($null -eq $r.system -and $r.gameVolume -eq 100 -and $null -eq $r.mumble) 'Telemetry numeric boundary bypassed'
'PASS: update source authorization, stale busy session retained, numeric telemetry boundary'
Import-Functions 'WebPanel.ps1' @('Invoke-Api','Read-Body')
function Test-Token($r){$true}
function Send-Json($c,$o,[int]$code=200,$h=@{}){[pscustomobject]@{Code=$code;Body=$o}}
$script:Names=@('fixture');$script:AdminComputer='admin';$script:Club=@{}
foreach($path in '/api/volume','/api/wake','/api/logout','/api/close-game'){
 $req=[pscustomobject]@{HttpMethod='PUT';Headers=@{};RemoteEndPoint=@{Address=[Net.IPAddress]::Loopback}}
 Assert ((Invoke-Api @{Request=$req} $path).Code -eq 405) "$path accepted unexpected method"
}
foreach($text in '{"name":"fixture"}','{broken',('x'*65537)){
 $bytes=[Text.Encoding]::UTF8.GetBytes($text);$stream=[IO.MemoryStream]::new($bytes)
 try{
  $req=[pscustomobject]@{ContentLength64=$bytes.Length;InputStream=$stream};$thrown=$false
  try{$obj=Read-Body $req}catch{$thrown=$true}
  Assert ($thrown -eq ($text -ne '{"name":"fixture"}')) 'HTTP body validation returned wrong outcome'
 }finally{$stream.Dispose()}
}
'PASS: mutating route methods, valid/invalid/oversize JSON bodies'
Import-Functions 'SimraceLauncher.ps1' @('Update-RemoteSessionEnd','Invoke-Agent')
$script:RemoteSessionEnd=@{id='expired';expires=[datetime]::UtcNow.AddSeconds(-1).Ticks};$script:RemoteSessionAck='';$script:Session=$null;$script:AgentShared=@{Records=@('unsent-statistics')}
Update-RemoteSessionEnd $null;Assert (-not $script:RemoteSessionEnd) 'Expired end-session still blocks on records'
# Use a unique short pipe name, since macOS domain sockets have a strict path length limit.
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'SimraceLauncher.ps1'),[ref]$null,[ref]$null)
$fn=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-Agent'},$true)
$name='srt'+[guid]::NewGuid().ToString('N').Substring(0,8)
. ([scriptblock]::Create($fn.Extent.Text.Replace("'SimraceAgent'","'$name'")))
$server=[IO.Pipes.NamedPipeServerStream]::new($name,[IO.Pipes.PipeDirection]::InOut,1,[IO.Pipes.PipeTransmissionMode]::Byte,[IO.Pipes.PipeOptions]::Asynchronous)
$ps=[powershell]::Create();[void]$ps.AddScript({param($server)
 $server.WaitForConnection();$reader=[IO.StreamReader]::new($server,[Text.Encoding]::UTF8,$false,4096,$true);$null=$reader.ReadLine();Start-Sleep -Milliseconds 300
}).AddArgument($server);$run=$ps.BeginInvoke()
try{
 $watch=[Diagnostics.Stopwatch]::StartNew();$r=Invoke-Agent @{action='status'} 1000 100;$watch.Stop()
 Assert (-not $r -and $watch.ElapsedMilliseconds -lt 1000) 'Pipe reply deadline did not close stalled client'
 $null=$ps.EndInvoke($run)
}finally{$server.Dispose();$ps.Dispose()}
'PASS: expired session release and bounded local pipe reply'
# A missing late package file is rejected before the version marker or any installed file changes.
Import-Functions 'Install-Launcher.ps1' @('Test-InstallPackage')
$temp=Join-Path ([IO.Path]::GetTempPath()) ('sr-package-'+[guid]::NewGuid().ToString('N'));$null=New-Item $temp -ItemType Directory
try{
 Set-Content (Join-Path $temp 'version.txt') 'new';$thrown=$false
 try{Test-InstallPackage $temp @('version.txt','facts.txt')}catch{$thrown=$true}
 Assert $thrown 'Incomplete package passed preflight'
 Set-Content (Join-Path $temp 'facts.txt') 'fixture';Test-InstallPackage $temp @('version.txt','facts.txt')
}finally{Remove-Item $temp -Recurse -Force}
'PASS: incomplete package preflight and complete package acceptance'
# Regression for a local wrong-account login: no remote status object exists in this path.
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'SimraceLauncher.ps1'),[ref]$null,[ref]$null)
$branch=$ast.Find({param($n)$n -is [Management.Automation.Language.IfStatementAst] -and $n.Extent.Text.StartsWith('if ($session.StrictAccount)')},$true)
function Stop-SessionWithError($a,$b){$script:StoppedWrongAccount=$true}
$session=@{StrictAccount=$true};$script:RemoteLaunchStatus=$null;$script:StoppedWrongAccount=$false
. ([scriptblock]::Create($branch.Extent.Text))
Assert $script:StoppedWrongAccount 'Wrong grey account was not rejected cleanly for local launch'
'PASS: wrong-account refusal without missing remote UI state'
Import-Functions 'SimraceAgent.ps1' @('Read-AgentLine')
$bytes=[Text.Encoding]::UTF8.GetBytes("{`"text`":`"проверка`"}`r`nignored")
$stream=[IO.MemoryStream]::new($bytes)
try{Assert ((Read-AgentLine $stream 8192 1000) -eq '{"text":"проверка"}') 'UTF-8 framing consumed another request'}finally{$stream.Dispose()}
$stream=[IO.MemoryStream]::new([Text.Encoding]::UTF8.GetBytes('x'*64));$thrown=$false
try{try{$null=Read-AgentLine $stream 32 1000}catch{$thrown=$true};Assert $thrown 'Oversize agent request accepted'}finally{$stream.Dispose()}
Import-Functions 'Install-Launcher.ps1' @('Restore-PreviousLauncher')
$temp=Join-Path ([IO.Path]::GetTempPath()) ('sr-rollback-'+[guid]::NewGuid().ToString('N'));$backup=Join-Path $temp 'backup';$target=Join-Path $temp 'target'
try{
 $null=New-Item $backup,$target -ItemType Directory -Force
 Set-Content (Join-Path $backup 'version.txt') 'old-version';Set-Content (Join-Path $backup 'fixture.ps1') 'old-script'
 Set-Content (Join-Path $target 'version.txt') 'new-version';Set-Content (Join-Path $target 'fixture.ps1') 'new-script'
 Restore-PreviousLauncher $backup $target
 Assert (((Get-Content (Join-Path $target 'version.txt') -Raw).Trim()) -eq 'old-version') 'Rollback did not restore old version'
 Assert (((Get-Content (Join-Path $target 'fixture.ps1') -Raw).Trim()) -eq 'old-script') 'Rollback did not restore old script'
}finally{Remove-Item $temp -Recurse -Force}
'PASS: bounded UTF-8 request framing and installed-file rollback'
