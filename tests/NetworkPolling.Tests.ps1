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
 $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'CockpitNetwork.ps1'),[ref]$null,[ref]$null)
 $assign=$ast.Find({param($n)$n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:QueryScript'},$true)
 $query=[scriptblock]::Create($assign.Right.Expression.ScriptBlock.Extent.Text.TrimStart('{').TrimEnd('}'))
 $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0);$listener.Start();$port=$listener.LocalEndpoint.Port
 $server=[powershell]::Create();[void]$server.AddScript({param($listener)
  $c=$listener.AcceptTcpClient();try{$s=$c.GetStream();$s.ReadTimeout=3000;$reader=[IO.StreamReader]::new($s);$null=$reader.ReadLine();$writer=[IO.StreamWriter]::new($s);$writer.AutoFlush=$true;$writer.WriteLine('{"ok":true,"computer":"127.0.0.1"}')}finally{$c.Close()}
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
foreach($file in 'Fleet.ps1','WebPanel.ps1'){
 $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'CockpitNetwork.ps1'),[ref]$null,[ref]$null)
 $assign=$ast.Find({param($n)$n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:QueryScript'},$true)
 $query=[scriptblock]::Create($assign.Right.Expression.ScriptBlock.Extent.Text.TrimStart('{').TrimEnd('}'))
 foreach($reported in 'simrace-unresolved.invalid','SIMRACE-OTHER','CONTROL-SAME'){
  $mapFile=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N')+'.json')
  '{"simrace-unresolved.invalid":"127.0.0.1"}'|Set-Content $mapFile
  $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0);$listener.Start();$port=$listener.LocalEndpoint.Port
  $state=[hashtable]::Synchronized(@{Stop=$false;Reported=$(if($reported -eq 'CONTROL-SAME'){'simrace-unresolved.invalid'}else{$reported});Lines=[Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())})
  $server=[powershell]::Create();[void]$server.AddScript({param($listener,$state)
   while(-not $state.Stop){
    if(-not $listener.Pending()){Start-Sleep -Milliseconds 5;continue}
    $c=$listener.AcceptTcpClient();try{
     $s=$c.GetStream();$s.ReadTimeout=4000;$reader=[IO.StreamReader]::new($s);$line=$reader.ReadLine();[void]$state.Lines.Add($line)
     $writer=[IO.StreamWriter]::new($s);$writer.AutoFlush=$true;$writer.WriteLine((@{ok=$true;computer=$state.Reported}|ConvertTo-Json -Compress))
    }finally{$c.Close()}
   }
  }).AddArgument($listener).AddArgument($state);$run=$server.BeginInvoke()
  try{
   $line=$(if($reported -in 'SIMRACE-OTHER','CONTROL-SAME'){'{"action":"shutdown"}'}else{'{"action":"status"}'})
   if($reported -eq 'CONTROL-SAME'){
    '{"profiles":[{"adminComputer":"SIMRACE-14","computers":14,"addresses":{"simrace-unresolved.invalid":"127.0.0.1"}}]}'|Set-Content $mapFile
    if($file -eq 'WebPanel.ps1'){
     $webAst=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'WebPanel.ps1'),[ref]$null,[ref]$null)
     $fn=$webAst.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-CockpitCommand'},$true)
     . ([scriptblock]::Create($fn.Extent.Text))
     $script:QueryScript=$query;$script:AgentPort=$port;$script:AddressFile=$null;$script:NetworkProfileFile=$mapFile;$script:AdminComputer='SIMRACE-14';$script:NetworkClubCount=14
     $api=Invoke-CockpitCommand @('simrace-unresolved.invalid') $line
     $r=@{Results=@{'simrace-unresolved.invalid'=($api['simrace-unresolved.invalid']|ConvertTo-Json -Compress)}}
    }else{
     $r=& $query @('simrace-unresolved.invalid') $port $line '' @{} $null $mapFile 'SIMRACE-14' 14
    }
   }else{$r=& $query @('simrace-unresolved.invalid') $port $line '' @{} $mapFile}
   $reply=$r.Results['simrace-unresolved.invalid']|ConvertFrom-Json
   if($reported -eq 'SIMRACE-OTHER'){Assert (-not $reply.ok) "$file trusted another computer";Assert (-not ($state.Lines -match 'shutdown')) "$file sent control command to stale IP"}
   else{Assert $reply.ok "$file failed IP fallback when DNS unavailable"}
   if($reported -eq 'CONTROL-SAME'){
    Assert ($state.Lines.Count -eq 2 -and $state.Lines[0] -match 'status' -and $state.Lines[1] -match 'shutdown') "$file did not preflight exact identity before command"
    $state.Lines.Clear()
    $foreign=& $query @('simrace-unresolved.invalid') $port $line '' @{} $null $mapFile 'SIMRACE-1' 8
    Assert (-not ($foreign.Results['simrace-unresolved.invalid']|ConvertFrom-Json).ok -and $state.Lines.Count -eq 0) "$file applied another club profile"
   }
  }finally{$state.Stop=$true;$null=$server.EndInvoke($run);$server.Dispose();$listener.Stop();Remove-Item $mapFile}
 }
}
'PASS: both panels use verified IP fallback without DNS and refuse commands to another computer at stale IP'
foreach($file in 'Fleet.ps1','WebPanel.ps1'){
 $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'CockpitNetwork.ps1'),[ref]$null,[ref]$null)
 $assign=$ast.Find({param($n)$n -is [Management.Automation.Language.AssignmentStatementAst] -and $n.Left.Extent.Text -eq '$script:QueryScript'},$true)
 $query=[scriptblock]::Create($assign.Right.Expression.ScriptBlock.Extent.Text.TrimStart('{').TrimEnd('}'))
 foreach($dropAck in $false,$true){
  $mapFile=Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N')+'.json')
  '{"127.0.0.1":"127.0.0.1"}'|Set-Content $mapFile
  $listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0);$listener.Start();$port=$listener.LocalEndpoint.Port
  $state=[hashtable]::Synchronized(@{Stop=$false;Drop=$dropAck;Lines=[Collections.ArrayList]::Synchronized([Collections.ArrayList]::new())})
  $server=[powershell]::Create();[void]$server.AddScript({param($listener,$state)
   while(-not $state.Stop){
    if(-not $listener.Pending()){Start-Sleep -Milliseconds 5;continue}
    $c=$listener.AcceptTcpClient();try{
     $s=$c.GetStream();$s.ReadTimeout=3000;$reader=[IO.StreamReader]::new($s);$line=$reader.ReadLine();[void]$state.Lines.Add($line)
     if(-not $state.Drop -or $line -match 'status'){
      $writer=[IO.StreamWriter]::new($s);$writer.AutoFlush=$true;$writer.WriteLine('{"ok":true,"computer":"127.0.0.1"}')
     }
    }finally{$c.Close()}
   }
  }).AddArgument($listener).AddArgument($state);$run=$server.BeginInvoke()
  try{
   $r=& $query @('127.0.0.1') $port '{"action":"shutdown"}' '' @{} $mapFile
   $reply=$r.Results['127.0.0.1']|ConvertFrom-Json
   Assert ($reply.ok -eq (-not $dropAck)) "$file lost/false acknowledgement not surfaced"
   Assert ($state.Lines.Count -eq 2 -and @($state.Lines|Where-Object{$_ -match 'shutdown'}).Count -eq 1) "$file duplicated command or opened an unused parallel connection"
  }finally{$state.Stop=$true;$null=$server.EndInvoke($run);$server.Dispose();$listener.Stop();Remove-Item $mapFile}
 }
}
'PASS: primary route sends command once, lost acknowledgement does not replay via fallback'
# Admin source remains restricted to its own profile, even when DNS is unavailable.
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'SimraceAgent.ps1'),[ref]$null,[ref]$null)
$fn=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-AdminSource'},$true)
. ([scriptblock]::Create($fn.Extent.Text))
$script:AdminExtraIps=@('26.6.226.99');$script:AdminComputer='unresolved-admin.invalid';$script:AdminIps=@();$script:AdminIpsUntil=[datetime]::MinValue
Assert (Test-AdminSource ([Net.IPAddress]::Parse('26.6.226.99'))) 'Configured admin address rejected without DNS'
Assert (-not (Test-AdminSource ([Net.IPAddress]::Loopback))) 'Unconfigured source allowed without DNS'
'PASS: exact configured admin IP allowed, unrelated source refused'
