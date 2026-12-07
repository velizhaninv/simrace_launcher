#Requires -Version 5.1
# Synthetic adapter/configuration records only. Does not read the host's network settings.
$ErrorActionPreference='Stop';$root=Split-Path $PSScriptRoot -Parent
function Assert($Value,$Message){if(-not $Value){throw $Message}}
function Import-Functions($File,$Names){
 $ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root $File),[ref]$null,[ref]$null)
 foreach($fn in $ast.FindAll({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $Names},$true)){
  Invoke-Expression ($fn.Extent.Text -replace '^function\s+','function script:')
 }
}
Import-Functions 'SimraceAgent.ps1' @('Select-LanIPv4','Update-OverlayCache','Invoke-NetRequest')
$adapters=@(
 [pscustomobject]@{Index=1;PhysicalAdapter=$true;NetConnectionStatus=2},
 [pscustomobject]@{Index=2;PhysicalAdapter=$false;NetConnectionStatus=2},
 [pscustomobject]@{Index=3;PhysicalAdapter=$true;NetConnectionStatus=7},
 [pscustomobject]@{Index=4;PhysicalAdapter=$true;NetConnectionStatus=2}
)
$configs=@(
 [pscustomobject]@{Index=1;IPEnabled=$true;IPAddress=@('192.168.1.80','192.168.1.80','26.6.1.2','100.108.1.2','fe80::1','192.168.999.1','192.168.1.2<script>','192.0.2.1')},
 [pscustomobject]@{Index=2;IPEnabled=$true;IPAddress=@('192.168.9.9')},
 [pscustomobject]@{Index=3;IPEnabled=$true;IPAddress=@('192.168.1.99')},
 [pscustomobject]@{Index=4;IPEnabled=$true;IPAddress=@('192.168.2.80')}
)
$ips=@(Select-LanIPv4 $adapters $configs)
Assert ($ips.Count -eq 2 -and $ips -contains '192.168.1.80' -and $ips -contains '192.168.2.80') 'Physical IPv4 selection included invalid, virtual, disconnected or VPN address'
Assert (@(Select-LanIPv4 @() $configs).Count -eq 0) 'Address returned without a connected physical adapter'
function Write-Log($m){}
function Get-BusyReason{''}
function Get-SessionReport{$null}
function Get-InstalledVersion{'fixture'}
function Get-UwfFilter{throw 'Status must not synchronously call CIM'}
function Get-WakeMacs{throw 'Status must not synchronously collect adapters'}
$script:OverlayData=@{};$script:LanIps=@();$script:LanIpsKnown=$false
function Apply-IpSample($Addresses,[bool]$Known){
 $script:Sample=@{LanIpsOk=$Known;LanIps=@($Addresses)}
 $ps=[pscustomobject]@{Disposed=$false}
 $ps|Add-Member ScriptMethod EndInvoke {param($a) $script:Sample}
 $ps|Add-Member ScriptMethod Dispose {$this.Disposed=$true}
 $script:TelemetryJob=@{Async=[pscustomobject]@{IsCompleted=$true};Ps=$ps}
 Update-OverlayCache
 Assert $ps.Disposed 'Completed collector leaked'
}
Apply-IpSample @('192.168.1.80') $true
$status=Invoke-NetRequest ([pscustomobject]@{action='status'}) ([Net.IPAddress]::Loopback)
$round=$status|ConvertTo-Json -Depth 8 -Compress|ConvertFrom-Json
Assert ($round.lanIpsKnown -and @($round.lanIps).Count -eq 1 -and $round.lanIps[0] -eq '192.168.1.80') 'Fast status or single-IP JSON shape lost address'
Apply-IpSample @('192.168.1.81') $true
Assert ($script:LanIps.Count -eq 1 -and $script:LanIps[0] -eq '192.168.1.81') 'DHCP change retained old address'
Apply-IpSample @() $true
Assert ($script:LanIpsKnown -and @($script:LanIps).Count -eq 0) 'No 192.168 address confused with failed collection'
Apply-IpSample @() $false
Assert (-not $script:LanIpsKnown -and @($script:LanIps).Count -eq 0) 'Failed collection showed stale address as current'
Import-Functions 'Fleet.ps1' @('Update-LanIpCell')
$row=[pscustomobject]@{LastLanIps=@();IpCell=[pscustomobject]@{Text='';ToolTip=''}}
Update-LanIpCell $row ([pscustomobject]@{lanIps=@('192.168.1.81','26.1.1.1');lanIpsKnown=$true}) $true
Assert ($row.IpCell.Text -eq '192.168.1.81') 'Desktop panel included VPN address'
Update-LanIpCell $row $null $false
Assert ($row.IpCell.Text -eq '192.168.1.81' -and $row.IpCell.ToolTip -match 'Последний') 'Offline desktop row lost or mislabelled last-known address'
Update-LanIpCell $row ([pscustomobject]@{lanIps=@();lanIpsKnown=$true}) $true
Assert (@($row.LastLanIps).Count -eq 0) 'Desktop panel did not clear removed address'
Update-LanIpCell $row ([pscustomobject]@{ok=$true}) $true
Assert ($row.IpCell.Text -match 'обновите агент') 'Old agent rendered a guessed address'
'PASS: connected physical IPv4 selection, VPN/virtual/invalid exclusion, duplicates, cached status, DHCP change, empty/error, desktop current/offline/old-agent states'
