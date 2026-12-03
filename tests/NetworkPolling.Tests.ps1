#Requires -Version 5.1
# Offline telemetry tests and loopback-only TCP fixtures; no Windows settings change.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
function Assert($v,$m){if(-not $v){throw $m}}
$err=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'SimraceAgent.ps1'),[ref]$null,[ref]$err)
if($err){throw ($err|Out-String)}
foreach($fn in $ast.FindAll({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Update-OverlayCache','Invoke-NetRequest'},$true)){. ([scriptblock]::Create($fn.Extent.Text))}
function Write-Log($m){}
function Get-UwfFilter{throw 'Status must not synchronously call CIM'}
function Get-WakeMacs{throw 'Status must not synchronously enumerate adapters'}
function Get-BusyReason{''}
function Get-SessionReport{$null}
function Get-InstalledVersion{'fixture'}
$script:TelemetryJob=@{Async=[pscustomobject]@{IsCompleted=$false};Ps=$null}
$watch=[Diagnostics.Stopwatch]::StartNew();Update-OverlayCache;$watch.Stop()
Assert ($watch.ElapsedMilliseconds -lt 500 -and $script:TelemetryJob) 'In-flight collector blocked main loop or duplicated'
$ps=[pscustomobject]@{Disposed=$false}
$ps|Add-Member ScriptMethod EndInvoke {param($a) @{Filter=[pscustomobject]@{CurrentEnabled=$true;NextEnabled=$true};OverlayOk=$true;Overlay=@{ok=$true;usedMb=64;freeMb=4032};PagesOk=$true;Pages=@('Z:\pagefile.sys|15000');MacsOk=$true;Macs=@('AA-BB-CC-DD-EE-FF')}}
$ps|Add-Member ScriptMethod Dispose {$this.Disposed=$true}
$script:TelemetryJob=@{Async=[pscustomobject]@{IsCompleted=$true};Ps=$ps}
Update-OverlayCache
Assert ($ps.Disposed -and -not $script:TelemetryJob -and $script:StatusFilter.CurrentEnabled -and $script:OverlayData.usedMb -eq 64) 'Collector results not cached/disposed'
$r=Invoke-NetRequest ([pscustomobject]@{action='status'}) ([Net.IPAddress]::Loopback)
Assert ($r.ok -and $r.uwfKnown -and $r.uwfNow -and $r.macs[0] -eq 'AA-BB-CC-DD-EE-FF') 'Fast status used live CIM or lost cached fields'
'PASS: running collector does not block or duplicate, completed collector applies cache, status reads cached UWF/MAC'
foreach($file in 'Fleet.ps1','WebPanel.ps1'){
 $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root $file),[ref]$null,[ref]$null)
 $assign=$ast.Find({param($n)$n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:QueryScript'},$true)
 $query=[scriptblock]::Create($assign.Right.Expression.ScriptBlock.Extent.Text.TrimStart('{').TrimEnd('}'))
 $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0);$listener.Start();$port=$listener.LocalEndpoint.Port
 $server=[powershell]::Create();[void]$server.AddScript({param($listener)
  $c=$listener.AcceptTcpClient();try{$s=$c.GetStream();$s.ReadTimeout=3000;$reader=[IO.StreamReader]::new($s);$null=$reader.ReadLine();$writer=[IO.StreamWriter]::new($s);$writer.AutoFlush=$true;$writer.WriteLine('{"ok":true,"computer":"fixture"}')}finally{$c.Close()}
 }).AddArgument($listener);$run=$server.BeginInvoke()
 try{
  $r=& $query @('127.0.0.1') $port '{"action":"status"}' '' @{}
  Assert (($r.Results['127.0.0.1']|ConvertFrom-Json).ok) "$file lost live response"
  $null=$server.EndInvoke($run)
 }finally{$listener.Stop();$server.Dispose()}
 $r=& $query @('127.0.0.1') $port '{"action":"status"}' '' @{}
 $failure=$r.Results['127.0.0.1']|ConvertFrom-Json
 Assert (-not $failure.ok -and $failure.error) "$file hid connection failure"
}
'PASS: desktop/web TCP pollers read real loopback response and expose connection refusal'
