#Requires -Version 5.1
# Offline tests: extract functions; never start a service or real game.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
function Assert($v,$m){if(-not $v){throw $m}}
function Import-Functions($f,$names){
 $err=$null;$ast=[System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root $f),[ref]$null,[ref]$err)
 if($err){throw ($err|Out-String)}
 foreach($fn in $ast.FindAll({param($n)$n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $names},$true)){Invoke-Expression ($fn.Extent.Text -replace '^function\s+','function script:')}
}
Import-Functions 'SimraceAgent.ps1' @('Invoke-NetRequest','Invoke-Request','Get-BusyReason','Update-AgentState')
function Write-Log($t){}
function Test-AdminSource($r){$script:Allowed}
function Get-Pending{''}
function Get-UwfFilter{@{CurrentEnabled=$true;NextEnabled=$true}}
function Get-InstalledVersion{'test'}
function Update-OverlayCache{}
function Update-Network{}
function Update-WaitingUpdate{}
$ip=[Net.IPAddress]::Loopback;$script:State='idle';$script:LauncherSeen=Get-Date
$game=[pscustomobject]@{id='acc';name='ACC';steam=$true;notices=@('Wheel')}
$script:LauncherReport=[pscustomobject]@{launchCatalog=@{games=@($game);accounts=@('club-a','club-b')};endSessionTarget='';game='';paused=$false}
$c=[pscustomobject]@{action='launch-game';gameId='acc';account='club-b';noticesReviewed=$true;requestId='request-0001'}
Assert (-not (Invoke-NetRequest $c $ip).ok) 'Unauthorized launch'
Assert (-not (Invoke-NetRequest ([pscustomobject]@{action='launch-options'}) $ip).ok) 'Catalog leaked'
$script:Allowed=$true
Assert ((Invoke-NetRequest ([pscustomobject]@{action='launch-options'}) $ip).accounts.Count -eq 2) 'Accounts missing'
foreach($account in '', 'foreign'){$c.account=$account;Assert (-not (Invoke-NetRequest $c $ip).ok) 'Bad account accepted'}
$c.account='club-b';$c.gameId='cmd.exe';Assert (-not (Invoke-NetRequest $c $ip).ok) 'Arbitrary executable accepted'
$c.gameId='acc';$c.noticesReviewed=$false;Assert (-not (Invoke-NetRequest $c $ip).ok) 'Notice not required'
$c.noticesReviewed=$true;$script:LauncherReport.game='busy';Assert (-not (Invoke-NetRequest $c $ip).ok) 'Running game replaced'
$script:LauncherReport.game='';$script:LauncherReport.paused=$true;Assert (-not (Invoke-NetRequest $c $ip).ok) 'Paused session accepted'
$script:LauncherReport.paused=$false;$script:SteamJob=@{id='busy'};Assert (-not (Invoke-NetRequest $c $ip).ok) 'Maintenance ignored'
$script:SteamJob=$null;$script:LauncherSeen=(Get-Date).AddSeconds(-20);Assert (-not (Invoke-NetRequest $c $ip).ok) 'Stale launcher accepted'
$script:LauncherSeen=Get-Date;Assert ((Invoke-NetRequest $c $ip).launchingGame) 'Valid start not queued'
$id=$script:LaunchGameCmd.id
Assert ($script:LaunchGameCmd.account -eq 'club-b' -and (Get-BusyReason) -eq 'запускается игра') 'Account lost'
Assert ((Invoke-NetRequest $c $ip).duplicate -and $script:LaunchGameCmd.id -eq $id) 'Retry duplicated launch'
Assert (-not (Invoke-NetRequest ([pscustomobject]@{action='reboot'}) $ip).ok) 'Reboot while queued'
$report=[pscustomobject]@{action='status';launchGameAck='wrong';session=$false;launchCatalog=$script:LauncherReport.launchCatalog;endSessionTarget='';game='';paused=$false}
Assert ((Invoke-Request $report).launchGame.id -eq $id) 'Wrong ack cleared command'
$report.launchGameAck=$id;$report|Add-Member NoteProperty launchGameError ''
Assert (-not (Invoke-Request $report).launchGame) 'Ack not cleared'
Assert ((Invoke-NetRequest $c $ip).duplicate) 'Ack retry relaunched'
$script:LaunchGameCmd=@{id='timeout';expires=[string][datetime]::UtcNow.AddSeconds(-1).Ticks};Update-AgentState
Assert (-not $script:LaunchGameCmd -and $script:LaunchGameError) 'Expiry not applied'
'PASS: source auth, account/game allowlists, notices, conflicts, stale launcher, idempotence, ack, expiry'
Import-Functions 'SimraceLauncher.ps1' @('Get-RemoteGameApp','Get-RemoteGameNotices','Get-RemoteLaunchCatalog','Update-RemoteGameLaunch','Get-RemoteLaunchStatus')
function Get-EndSessionTarget{''}
function Start-ClubSession{$script:TimerState='running';$script:SessionStarts++}
function Show-Launcher{}
function Exit-ServiceMode{}
function Start-App($a,$choose){$script:Starts++;$script:StartedApp=$a;$script:Choose=$choose;$script:Session=@{Stage='closing-steam';Seen=$false;GameUp=$false}}
$AdminPanel=[pscustomobject]@{Visibility='Collapsed'};$NoticePanel=[pscustomobject]@{Visibility='Collapsed'}
$script:Config=[pscustomobject]@{categories=@()}
$script:Tiles=@([pscustomobject]@{Tag=[pscustomobject]@{Id='acc';Name='ACC';Kind='steam';SteamAppId='805550';Account='default';Category='race'}})
$script:SteamRoot=Join-Path ([IO.Path]::GetTempPath()) ('simrace-steam-'+[guid]::NewGuid().ToString('N'));$script:SteamExe='steam.exe'
New-Item (Join-Path $script:SteamRoot 'config') -ItemType Directory -Force|Out-Null
'"users" { "76561198000000001" { "AccountName" "club-a" } "76561198000000002" { "AccountName" "club-b" } }'|Set-Content (Join-Path $script:SteamRoot 'config/loginusers.vdf')
try{
 $script:LaunchGameAck='';$script:Session=$null;$script:TimerState='idle';$script:Starts=0;$script:SessionStarts=0
 $cmd=[pscustomobject]@{id='live-1';gameId='acc';account='club-b';noticesReviewed=$true;target='';expires=[string][datetime]::UtcNow.AddSeconds(30).Ticks}
 Update-RemoteGameLaunch $cmd
 Assert ($script:Starts -eq 1 -and $script:StartedApp.Account -eq 'club-b' -and -not $script:Choose -and $script:SessionStarts -eq 1) "Launch failed: $script:LaunchGameError"
 Assert ($script:Tiles[0].Tag.Account -eq 'default') 'Saved account changed'
 Update-RemoteGameLaunch $cmd;Assert ($script:Starts -eq 1) 'Poll relaunched game'
 $script:Session.Stage='waiting-login';Assert ((Get-RemoteLaunchStatus).state -eq 'waiting-account') 'Waiting state lost'
 $script:Session.Stage='running';$script:Session.Seen=$true;$script:Session.AskedInSteam=$true;Assert ((Get-RemoteLaunchStatus).state -eq 'running') 'Running state lost'
 $script:Session=$null;Assert ((Get-RemoteLaunchStatus).state -eq 'finished') 'Finished state lost'
 $cmd.id='busy2';$script:Session=@{Stage='running'};Update-RemoteGameLaunch $cmd;Assert ($script:LaunchGameError -and $script:Starts -eq 1) 'Late busy conflict ignored'
 $script:Session=$null;$cmd.id='bad-account';$cmd.account='foreign';Update-RemoteGameLaunch $cmd;Assert ($script:LaunchGameError -and $script:Starts -eq 1) 'Account not revalidated'
 $cmd.id='bad-notice';$cmd.account='club-b';$cmd.noticesReviewed=$false;Update-RemoteGameLaunch $cmd;Assert ($script:LaunchGameError -and $script:Starts -eq 1) 'Notice not revalidated'
 $round=@{launchCatalog=(Get-RemoteLaunchCatalog)}|ConvertTo-Json -Depth 7 -Compress|ConvertFrom-Json
 Assert ($round.launchCatalog.games[0].notices[0] -and $round.launchCatalog.accounts.Count -eq 2) 'JSON nesting lost'
}finally{Remove-Item $script:SteamRoot -Recurse -Force}
'PASS: saved-account parser, account override, session start, duplicate delivery, statuses, late validation, JSON depth'
# The ordinary local login flow may accept another account; remote launch must not.
$ast=[System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'SimraceLauncher.ps1'),[ref]$null,[ref]$null)
$branch=$ast.Find({param($n)$n -is [System.Management.Automation.Language.IfStatementAst] -and $n.Extent.Text.StartsWith('if ($session.RemoteLaunchId)')},$true)
Assert ($null -ne $branch) 'Missing remote account guard'
function Stop-SessionWithError($Title,$Message){$script:StoppedWrongAccount=$true}
function Invoke-AppLaunch{$script:WrongAccountLaunches++}
function Get-SteamActiveAccount{'wrong-account'}
$session=@{RemoteLaunchId='guard'};$script:RemoteLaunchStatus=@{};$script:WrongAccountLaunches=0
& ([scriptblock]::Create($branch.Extent.Text))
Assert ($script:StoppedWrongAccount -and $script:WrongAccountLaunches -eq 0 -and $script:RemoteLaunchStatus.state -eq 'error') 'Wrong account was remotely launched'
$session=@{};& ([scriptblock]::Create($branch.Extent.Text))
Assert ($script:WrongAccountLaunches -eq 1) 'Existing local account flow altered'
'PASS: remote wrong-account guard, unchanged local alternative-account flow'
Import-Functions 'WebPanel.ps1' @('Invoke-Api')
function Test-Token($r){$script:Authenticated}
function Read-Body($r){$r.Body}
function Send-Json($c,$o,$code=200,$headers=@{}){@{Code=$code;Body=$o}}
function Invoke-CockpitCommand($names,$line,$lines){
 $script:LastWebCommand=$line|ConvertFrom-Json
 @{$names[0]=(Invoke-NetRequest $script:LastWebCommand ([Net.IPAddress]::Loopback))}
}
$script:Names=@('SIMRACE-1');$script:Allowed=$true;$script:LaunchGameCmd=$null;$script:LauncherSeen=Get-Date
$script:LauncherReport=[pscustomobject]@{launchCatalog=@{games=@($game);accounts=@('club-a','club-b')};endSessionTarget='';game='';paused=$false}
$req=[pscustomobject]@{HttpMethod='POST';Headers=@{'X-Simrace'='1'};RemoteEndPoint=@{Address=[Net.IPAddress]::Loopback};Body=@{name='SIMRACE-1';gameId='acc';account='club-b';requestId='web-test-0001';noticesReviewed=$true}}
$ctx=@{Request=$req}
Assert ((Invoke-Api $ctx '/api/launch-options').Code -eq 401) 'Web accounts leaked without login'
$script:Authenticated=$true;$req.Headers.Clear()
Assert ((Invoke-Api $ctx '/api/launch-game').Code -eq 403) 'Web CSRF header not required'
$req.Headers['X-Simrace']='1';$req.Body.name='outside'
Assert ((Invoke-Api $ctx '/api/launch-game').Code -eq 400) 'Unknown cockpit accepted'
$req.Body.name='SIMRACE-1'
Assert ((Invoke-Api $ctx '/api/launch-options').Body.accounts.Count -eq 2) 'Web catalog missing accounts'
$result=Invoke-Api $ctx '/api/launch-game'
Assert ($result.Body.ok -and $script:LastWebCommand.account -eq 'club-b' -and $script:LaunchGameCmd.account -eq 'club-b') 'Web-to-agent account selection lost'
$req.HttpMethod='GET'
Assert ((Invoke-Api $ctx '/api/launch-game').Code -eq 405) 'State-changing GET accepted'
'PASS: web authentication, CSRF, exact cockpit validation, catalog, chosen-account command forwarding, POST requirement'
Add-Type @'
public static class SimraceNative {
 public static System.IntPtr UtilityWindow = new System.IntPtr(123);
 public static bool UtilityShown = true;
 public static System.IntPtr FindUtilityWindow(int[] pids) { return UtilityWindow; }
 public static bool ShowUtilityAboveLauncher(System.IntPtr window) { return UtilityShown; }
}
'@
function Get-Process { param($Name,$ErrorAction) @([pscustomobject]@{Id=123;SessionId=1}) }
$Window=[pscustomobject]@{Topmost=$true}
$script:LauncherSessionId=1
# Radmin is a fixed utility, never an arbitrary remote executable.
$script:LaunchGameCmd=$null;$script:LauncherReport|Add-Member NoteProperty supportsRemoteRadmin $true -Force
$script:Allowed=$false
Assert (-not (Invoke-NetRequest ([pscustomobject]@{action='open-radmin'}) $ip).ok) 'Unauthorized Radmin open'
$script:Allowed=$true;$script:LauncherSeen=Get-Date
$answer=Invoke-NetRequest ([pscustomobject]@{action='open-radmin'}) $ip
Assert $answer.openingRadmin 'Radmin command not queued'
$radminId=$script:RadminCmd.id
$null=Invoke-NetRequest ([pscustomobject]@{action='open-radmin'}) $ip
Assert ($radminId -eq $script:RadminCmd.id) 'Radmin duplicated while pending'
Assert (-not (Invoke-NetRequest $c $ip).ok) 'Game accepted while Radmin queued'
Import-Functions 'SimraceLauncher.ps1' @('Update-RemoteRadmin')
function Start-Utility($Utility,[switch]$ReportErrors){
 $script:UtilityCalls++;Assert $ReportErrors 'Radmin errors not propagated'
 if($script:UtilityFails){throw 'Radmin missing'}
}
$script:RadminUtility=[pscustomobject]@{Name='Radmin VPN';Watch=@('RvRvpnGui')};$script:UtilityCalls=0
$gameSession=$script:Session=@{Stage='running';marker='keep-game'}
Update-RemoteRadmin $script:RadminCmd
Assert ($script:UtilityCalls -eq 1 -and $script:RadminAck -eq $radminId -and -not $script:RadminError -and $script:Session.marker -eq 'keep-game') 'Radmin open modified game or failed'
Update-RemoteRadmin $script:RadminCmd
Assert ($script:UtilityCalls -eq 1) 'Repeated poll reopened Radmin'
$report=[pscustomobject]@{action='status';radminAck=$radminId;radminError='';session=$true;supportsRemoteRadmin=$true}
$null=Invoke-Request $report
Assert (-not $script:RadminCmd -and $script:RadminOpenedAt) 'Radmin ack not applied'
$script:UtilityFails=$true
Update-RemoteRadmin ([pscustomobject]@{id='failure-radmin';expires=[string][datetime]::UtcNow.AddSeconds(30).Ticks})
Assert ($script:RadminError -eq 'Radmin missing') 'Radmin launch failure hidden'
'PASS: Radmin source auth, fixed utility command, duplicate suppression, conflict, game preserved, ack and launch error'
# PersonaName is the UI label; AccountName remains the launch ID.
$script:RemoteCatalog=$null
$script:SteamRoot=Join-Path ([IO.Path]::GetTempPath()) ('simrace-persona-'+[guid]::NewGuid().ToString('N'))
New-Item (Join-Path $script:SteamRoot 'config') -ItemType Directory -Force|Out-Null
'"users" { "76561198000000001" { "AccountName" "club-a" "PersonaName" "SimRace14" } "76561198000000002" { "AccountName" "club-b" "PersonaName" "Second \"Driver\"" } }'|Set-Content (Join-Path $script:SteamRoot 'config/loginusers.vdf')
try {
 $catalog=Get-RemoteLaunchCatalog
 Assert ($catalog.accounts.Count -eq 2 -and $catalog.accounts[0].id -eq 'club-a' -and $catalog.accounts[0].name -eq 'SimRace14' -and $catalog.accounts[1].name -eq 'Second "Driver"') 'Steam nickname or internal login parsed incorrectly'
 $script:LauncherReport=[pscustomobject]@{launchCatalog=$catalog;supportsLaunchCancel=$true;game='';paused=$false;endSessionTarget='';remoteLaunch=$null}
 $script:LaunchGameCmd=$null;$script:RadminCmd=$null;$script:LauncherSeen=Get-Date
 $c.account='club-a';$c.requestId='nickname-account-test'
 Assert ((Invoke-NetRequest $c $ip).ok -and $script:LaunchGameCmd.account -eq 'club-a') 'Nickname selection did not retain login ID'
}finally{Remove-Item $script:SteamRoot -Recurse -Force}
Import-Functions 'SimraceLauncher.ps1' @('Update-RemoteLaunchCancel')
$launch=$script:LaunchGameCmd
$cancel=[pscustomobject]@{action='cancel-launch';launchId=$launch.id}
$script:Allowed=$false
Assert (-not (Invoke-NetRequest $cancel $ip).ok) 'Unauthorized cancellation accepted'
$script:Allowed=$true
Assert ((Invoke-NetRequest $cancel $ip).cancellingLaunch) 'Pending launch cancellation rejected'
$cancelId=$script:CancelLaunchCmd.id
Assert ((Invoke-NetRequest $cancel $ip).ok -and $script:CancelLaunchCmd.id -eq $cancelId) 'Duplicate cancellation queued twice'
$script:Session=$null;$script:RemoteLaunchStatus=@{id='earlier';state='finished'};$script:CancelLaunchAck='';$script:Starts=0
Update-RemoteLaunchCancel $script:CancelLaunchCmd
Assert ($script:RemoteLaunchStatus.state -eq 'cancelled' -and $script:CancelLaunchAck -eq $cancelId) 'Pre-delivery cancellation not applied'
Update-RemoteGameLaunch $launch
Assert ($script:Starts -eq 0) 'Cancelled late-delivered game command executed'
$ack=[pscustomobject]@{action='status';cancelLaunchAck='wrong';cancelLaunchError='';session=$false;supportsLaunchCancel=$true}
$null=Invoke-Request $ack
Assert ($script:CancelLaunchCmd.id -eq $cancelId) 'Wrong cancellation ack cleared queue'
$ack.cancelLaunchAck=$cancelId;$null=Invoke-Request $ack
Assert (-not $script:CancelLaunchCmd -and -not $script:LaunchGameCmd) 'Cancellation did not clear pending launch'
Assert ((Invoke-NetRequest $cancel $ip).duplicate) 'Acknowledged cancel did not deduplicate'
function Find-SessionGameWindow($s){[IntPtr]::Zero}
function Stop-Launch{$script:StopLaunchCalls++;$script:Session=$null}
$script:StopLaunchCalls=0;$script:TimerState='running'
$script:Session=@{RemoteLaunchId='waiting';Stage='waiting-login';Seen=$false;GameUp=$false}
$script:RemoteLaunchStatus=@{id='waiting';state='waiting-account'}
$cmd=[pscustomobject]@{id='cancel-wait';launchId='waiting';expires=[string][datetime]::UtcNow.AddSeconds(30).Ticks}
Update-RemoteLaunchCancel $cmd
Assert ($script:StopLaunchCalls -eq 1 -and -not $script:Session -and $script:TimerState -eq 'running') 'Waiting-login cancellation did not preserve club session'
$script:Session=@{RemoteLaunchId='running';Seen=$true;GameUp=$true}
$cmd.id='cancel-running';$cmd.launchId='running'
Update-RemoteLaunchCancel $cmd
Assert ($script:CancelLaunchError -and $script:StopLaunchCalls -eq 1 -and $script:Session.RemoteLaunchId -eq 'running') 'Already running game was closed'
$cmd.id='wrong-target';$cmd.launchId='another'
Update-RemoteLaunchCancel $cmd
Assert ($script:StopLaunchCalls -eq 1 -and $script:CancelLaunchError) 'Cancellation affected another launch'
# Radmin acknowledgement follows observed foreground success, not process start.
$script:UtilityFails=$false;$script:RadminOpening=$null;$script:RadminAck='';[SimraceNative]::UtilityWindow=[IntPtr]::Zero
$rc=[pscustomobject]@{id='radmin-visible';expires=[string][datetime]::UtcNow.AddSeconds(30).Ticks}
$before=$script:UtilityCalls
Update-RemoteRadmin $rc
Assert (-not $script:RadminAck -and $script:RadminOpening -and $script:UtilityCalls -eq ($before+1)) 'Radmin acknowledged before window existed'
[SimraceNative]::UtilityWindow=[IntPtr]123;[SimraceNative]::UtilityShown=$false
Update-RemoteRadmin $rc
Assert (-not $script:RadminAck -and $script:UtilityCalls -eq ($before+1)) 'Radmin acknowledged behind launcher or restarted repeatedly'
[SimraceNative]::UtilityShown=$true
Update-RemoteRadmin $rc
Assert ($script:RadminAck -eq $rc.id -and -not $script:RadminError -and -not $Window.Topmost) 'Radmin foreground success not acknowledged'
$rc.id='radmin-timeout';[SimraceNative]::UtilityWindow=[IntPtr]::Zero
Update-RemoteRadmin $rc
$script:RadminOpening.until=(Get-Date).AddSeconds(-1)
Update-RemoteRadmin $rc
Assert ($script:RadminError -and $script:RadminAck -eq $rc.id) 'Radmin visibility timeout hidden'
'PASS: nickname labels/login IDs, pending and Steam-login cancellation, stale command suppression, exact-target/running-game guards, Radmin foreground/timeout acknowledgement'
$script:CancelLaunchCmd=$null;$script:CancelLaunchLastId='';$script:CancelLaunchError=''
$script:LaunchGameCmd=$null;$script:RadminCmd=$null;$script:LauncherSeen=Get-Date
$script:LauncherReport=[pscustomobject]@{supportsLaunchCancel=$true;remoteLaunch=@{id='api-cancel-target';state='waiting-account'}}
$req.HttpMethod='POST';$req.Body=@{name='SIMRACE-1';launchId='api-cancel-target'}
$script:Authenticated=$false
Assert ((Invoke-Api $ctx '/api/cancel-launch').Code -eq 401) 'Cancel API leaked without auth'
$script:Authenticated=$true;$req.Headers.Clear()
Assert ((Invoke-Api $ctx '/api/cancel-launch').Code -eq 403) 'Cancel API missing CSRF protection'
$req.Headers['X-Simrace']='1';$req.Body.name='outside'
Assert ((Invoke-Api $ctx '/api/cancel-launch').Code -eq 400) 'Cancel API accepted unknown cockpit'
$req.Body.name='SIMRACE-1'
Assert ((Invoke-Api $ctx '/api/cancel-launch').Body.cancellingLaunch -and $script:CancelLaunchCmd.launchId -eq 'api-cancel-target') 'Cancel API lost exact target'
$req.HttpMethod='GET'
Assert ((Invoke-Api $ctx '/api/cancel-launch').Code -eq 405) 'Cancel API permits GET'
$script:CancelLaunchCmd.expires=[string][datetime]::UtcNow.AddSeconds(-1).Ticks
Update-AgentState
Assert (-not $script:CancelLaunchCmd -and $script:CancelLaunchError) 'Cancel timeout not reported'
'PASS: cancel API auth/CSRF/POST/cockpit validation, exact ID forwarding, expiry'
