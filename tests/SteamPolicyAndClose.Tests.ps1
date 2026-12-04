#Requires -Version 5.1
# Isolated account/close-game tests: synthetic VDF, no Steam or Windows actions.
$ErrorActionPreference='Stop';$root=Split-Path $PSScriptRoot -Parent
function Assert($Value,$Message){if(-not $Value){throw $Message}}
function Import-Functions($File,$Names){
 $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root $File),[ref]$null,[ref]$null)
 foreach($fn in $ast.FindAll({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $Names},$true)){Invoke-Expression ($fn.Extent.Text -replace '^function\s+','function script:')}
}
Import-Functions 'SimraceLauncher.ps1' @('Get-SavedSteamAccounts','Test-GameUsesSteam','Get-GameLaunchPolicy','Get-TileExtras','Get-TileMenuActions','Start-App','Get-GameTarget','Update-RemoteGameClose')
Add-Type 'public static class SimraceNative { public static void MinimizeOtherWindows(System.IntPtr h) {} public static void SetBackground(bool b) {} }'
function Write-Log($m){}
function Show-Waiting($a,$b,$c){}
function Stop-BootGuard{}
function Get-SteamProcesses{if($script:SteamRunning){@([pscustomobject]@{ProcessName='steam'})}else{@()}}
function Start-Process{param($FilePath,$ArgumentList) $script:SteamStarts++}
function Get-SteamActiveAccount{$script:ActiveAccount}
function Invoke-AppLaunch{$script:Launches++}
function Set-SessionStage($Stage){$script:Session.Stage=$Stage}
function Stop-CurrentGame{$script:CloseCalls++}
$before=$env:COMPUTERNAME;$env:COMPUTERNAME='SIMRACE-14'
$script:SteamRoot=Join-Path ([IO.Path]::GetTempPath()) ('sr-policy-'+[guid]::NewGuid().ToString('N'));$null=New-Item (Join-Path $script:SteamRoot 'config') -ItemType Directory -Force
$vdf=Join-Path $script:SteamRoot 'config/loginusers.vdf';$script:Config=[pscustomobject]@{askSteamAccount=$true};$script:SteamExe='fixture-steam';$script:SteamMaintenance=$null
try{
 @'
"users" {
 "76561198000000001" { "AccountName" "club_gray_login" "PersonaName" "SimRace14" }
 "76561198000000002" { "AccountName" "PREM_BOLSHAK_1" "PersonaName" "Yellow One" }
 "76561198000000003" { "AccountName" "SimRace4" "PersonaName" "SimRace4" }
}
'@|Set-Content $vdf -Encoding UTF8
 $app=[pscustomobject]@{Id='acc';Name='ACC';Kind='steam';SteamAppId='805550';Category='racing';Account='PREM_BOLSHAK_1';Extra=[pscustomobject]@{Name='Запустить сервер'};Extra2=$null}
 $p=Get-GameLaunchPolicy $app;Assert ($p.Account -eq 'club_gray_login' -and -not $p.Choose -and $p.Strict) 'RACING selected wrong current/yellow/other PC account'
 $app.Category='FUN';$p=Get-GameLaunchPolicy $app;Assert ($p.Account -eq 'club_gray_login' -and -not $p.Choose) 'FUN did not use own grey account'
 $app.Category='pro';$p=Get-GameLaunchPolicy $app;Assert ($p.Choose -and -not $p.Account) 'PRO bypassed native chooser'
 $app.Category='racing';$p=Get-GameLaunchPolicy $app $true;Assert ($p.Choose -and -not $p.Strict) 'Explicit other-account command lost'
 $menu=@(Get-TileMenuActions $app);Assert ($menu.Count -eq 2 -and $menu[0].Name -eq 'Запустить сервер' -and $menu[1].Action -eq 'choose-steam') 'ACC lost server or account menu entry'
 $plain=[pscustomobject]@{Kind='exe';SteamAppId=$null;Category='';Account=$null;Extra=$null;Extra2=$null}
 Assert (-not (Get-GameLaunchPolicy $plain).Choose -and @(Get-TileMenuActions $plain).Count -eq 0) 'Non-Steam game forced through Steam'
 $env:COMPUTERNAME='SIMRACE-8';$p=Get-GameLaunchPolicy $app;Assert (-not $p.Choose -and $p.Error -and -not $p.Account) 'Missing own grey account opened chooser or used another PC login'
 $env:COMPUTERNAME='SIMRACE-14';$script:Launches=0;$script:SteamRunning=$true;$script:ActiveAccount='club_gray_login';$TxtOverlayTitle=[pscustomobject]@{Text=''};$TxtOverlayText=[pscustomobject]@{Text=''}
 Start-App $app;Assert ($script:Launches -eq 1 -and $script:Session.Account -eq 'club_gray_login' -and $script:Session.StrictAccount) 'Shared Start-App bypassed grey policy'
 $app.Category='pro';Start-App $app;Assert ($script:Session.ChooseAccount -and $script:Session.Stage -eq 'closing-steam' -and $script:Launches -eq 1) 'Shared Start-App skipped PRO choice'
 $app.Category='racing';Start-App $app $true;Assert $script:Session.ChooseAccount 'Manual choice did not override FUN/RACING default'
 $iracing=[pscustomobject]@{Id='iracing';Name='iRacing';Kind='exe';SteamAppId=$null;Category='pro';Account=$null;Extra=$null;Extra2=$null}
 Assert ((Get-GameLaunchPolicy $iracing).Choose -and @(Get-TileMenuActions $iracing).Count -eq 1) 'PRO iRacing without Steam ID skipped chooser or right-click account menu'
 Start-App $iracing;Assert ($script:Session.ChooseAccount -and $script:Session.Stage -eq 'closing-steam' -and $script:Session.App.Kind -eq 'exe') 'iRacing executable started before account selection'

 $saved=Get-Content $vdf -Raw;($saved -replace '"SimRace4"','"SimRace14"')|Set-Content $vdf -Encoding UTF8
 $p=Get-GameLaunchPolicy $app;Assert (-not $p.Choose -and $p.Error -and -not $p.Account) 'Ambiguous grey names opened chooser or picked arbitrary account'
 $app.Account='club_gray_login';$p=Get-GameLaunchPolicy $app;Assert ($p.Account -eq 'club_gray_login') 'Valid explicit mapping did not disambiguate identical names'
 Import-Functions 'SimraceLauncher.ps1' @('Update-RemoteGameLaunch','Get-RemoteGameApp','Get-RemoteGameNotices')
 function Get-EndSessionTarget{'session:fixture'}
 function Show-Launcher{}
 $AdminPanel=[pscustomobject]@{Visibility='Collapsed'};$NoticePanel=[pscustomobject]@{Visibility='Collapsed'}
 $script:Tiles=@([pscustomobject]@{Tag=$app});$script:Session=$null;$script:TimerState='running';$script:RemoteSessionEnd=$null;$script:SteamMaintenance=$null
 $app.Category='pro';$remote=[pscustomobject]@{id='remote-pro';gameId='acc';target='session:fixture';noticesReviewed=$true;expires=[string][datetime]::UtcNow.AddSeconds(30).Ticks}
 Update-RemoteGameLaunch $remote
 Assert ($script:Session.ChooseAccount -and $script:Session.RemoteLaunchId -eq 'remote-pro') 'Remote PRO launch bypassed native chooser'
 $script:Session=$null;$script:Tiles=@([pscustomobject]@{Tag=$iracing});$remote.gameId='iracing';$remote.id='remote-iracing';Update-RemoteGameLaunch $remote
 Assert ($script:Session.ChooseAccount -and $script:Session.RemoteLaunchId -eq 'remote-iracing') 'Remote iRacing bypassed account choice'
 $script:Tiles=@([pscustomobject]@{Tag=$app});$remote.gameId='acc'

 $script:Session=$null;$app.Category='fun';$remote.id='remote-fun';Update-RemoteGameLaunch $remote
 Assert ($script:Session.Account -eq 'club_gray_login' -and -not $script:Session.ChooseAccount) 'Remote FUN launch bypassed own grey account'
 'PASS: grey account login/persona resolution, exact cockpit, FUN/RACING/PRO, explicit chooser, missing/ambiguous accounts, ACC server menu, non-Steam, shared launch entry'
 # Close only the exact game instance, keep the club timer running, acknowledge completion.
 $script:CloseGameAck='';$script:ClosingRemoteGame=$null;$script:CloseCalls=0;$script:TimerState='running';$script:Session=@{App=@{Id='acc'};GameStart=Get-Date}
 $target=Get-GameTarget;$cmd=[pscustomobject]@{id='close-fixture';target=$target;expires=[string][datetime]::UtcNow.AddSeconds(30).Ticks}
 Update-RemoteGameClose $cmd;Update-RemoteGameClose $cmd
 Assert ($script:CloseCalls -eq 1 -and -not $script:CloseGameAck -and $script:TimerState -eq 'running') 'Close duplicated, ended session, or acknowledged before game exit'
 $script:Session=$null;Update-RemoteGameClose $cmd;Update-RemoteGameClose $cmd
 Assert ($script:CloseGameAck -eq $cmd.id -and $script:CloseCalls -eq 1) 'Close acknowledgement/idempotence failed'
 $script:Session=@{App=@{Id='acc'};GameStart=(Get-Date).AddSeconds(1)};$cmd.id='stale-close';Update-RemoteGameClose $cmd
 Assert ($script:CloseCalls -eq 1 -and $script:CloseGameError) 'Stale close hit another game instance'
 $cmd.id='expired';$cmd.target=Get-GameTarget;$cmd.expires=[string][datetime]::UtcNow.AddSeconds(-1).Ticks;Update-RemoteGameClose $cmd
 Assert ($script:CloseCalls -eq 1) 'Expired close was executed'
 'PASS: exact-instance game close, session timer preserved, delayed acknowledgement, duplicate delivery, stale/expired command guards'
}finally{$env:COMPUTERNAME=$before;Remove-Item $script:SteamRoot -Recurse -Force}
# Service-side authorization and exact target are independent of launcher-side validation.
Import-Functions 'SimraceAgent.ps1' @('Invoke-NetRequest','Invoke-Request','Get-BusyReason')
function Test-AdminSource($r){$script:Allowed}
function Get-Pending{''}
$script:State='idle';$script:CloseGameCmd=$null;$script:CancelLaunchCmd=$null;$script:RadminCmd=$null;$script:LaunchGameCmd=$null;$script:StartSessionCmd=$null;$script:EndSessionCmd=$null;$script:SteamJob=$null;$script:LauncherSeen=Get-Date
$script:LauncherReport=[pscustomobject]@{supportsGameClose=$true;gameRunning=$true;gameTarget='game:fixture:1'}
$script:Allowed=$false;$ip=[Net.IPAddress]::Loopback;$request=[pscustomobject]@{action='close-game';target='game:fixture:1'}
Assert (-not (Invoke-NetRequest $request $ip).ok) 'Untrusted source could close game'
$script:Allowed=$true;$request.target='game:other:1';Assert (-not (Invoke-NetRequest $request $ip).ok) 'Service accepted stale target'
$request.target='game:fixture:1';Assert (Invoke-NetRequest $request $ip).ok 'Service rejected exact game close'
$id=$script:CloseGameCmd.id;Assert ((Invoke-NetRequest $request $ip).ok -and $script:CloseGameCmd.id -eq $id) 'Retry replaced queued close'
Assert (-not (Invoke-NetRequest ([pscustomobject]@{action='reboot'}) $ip).ok) 'Reboot raced queued game close'
'PASS: close service source checks, stale target refusal, pending idempotence, conflicting command refusal'
Import-Functions 'WebPanel.ps1' @('Invoke-Api')
function Test-Token($r){$script:Authenticated}
function Read-Body($r){$r.Body}
function Send-Json($c,$body,[int]$code=200,$headers=@{}){[pscustomobject]@{Code=$code;Body=$body}}
function Invoke-CockpitCommand($names,$line,$lines){$script:Forwarded=$line|ConvertFrom-Json;@{$names[0]=@{ok=$true}}}
$script:Names=@('fixture');$req=[pscustomobject]@{HttpMethod='POST';Headers=@{'X-Simrace'='1'};RemoteEndPoint=@{Address=[Net.IPAddress]::Loopback};Body=@{name='fixture';target='game:fixture:1'}};$ctx=@{Request=$req}
$script:Authenticated=$false;Assert ((Invoke-Api $ctx '/api/close-game').Code -eq 401) 'Close API allowed without login'
$script:Authenticated=$true;$req.Headers=@{};Assert ((Invoke-Api $ctx '/api/close-game').Code -eq 403) 'Close API accepted missing CSRF header'
$req.Headers=@{'X-Simrace'='1'};$req.HttpMethod='GET';Assert ((Invoke-Api $ctx '/api/close-game').Code -eq 405) 'Close API accepted GET'
$req.HttpMethod='POST';$req.Body.name='other';Assert ((Invoke-Api $ctx '/api/close-game').Code -eq 400) 'Close API accepted unknown cockpit'
$req.Body.name='fixture';$r=Invoke-Api $ctx '/api/close-game';Assert ($r.Body.ok -and $script:Forwarded.action -eq 'close-game' -and $script:Forwarded.target -eq 'game:fixture:1') 'Close API lost exact target'
'PASS: close API authentication, CSRF, POST, cockpit validation and exact-target forwarding'
