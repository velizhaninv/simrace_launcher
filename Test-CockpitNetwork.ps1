#Requires -Version 5.1
<# Read-only network diagnostics. Run on the management PC. #>
[CmdletBinding()]
param([string[]]$ComputerName, [int]$Port=47615)
$ErrorActionPreference='Continue'
if(-not $ComputerName){
 $config=Get-Content (Join-Path $PSScriptRoot 'apps.json') -Raw -Encoding UTF8|ConvertFrom-Json
 $count=$(if($config.club.computers){[int]$config.club.computers}else{14})
 $ComputerName=@(1..$count|ForEach-Object{"SIMRACE-$_"})
}
Write-Host "Management computer: $env:COMPUTERNAME. Time: $(Get-Date -Format o)"
Get-NetIPConfiguration | Select-Object InterfaceAlias,IPv4Address,DNSServer | Format-List | Out-Host
foreach($name in $ComputerName){
 $addresses=@()
 try{$addresses=@([Net.Dns]::GetHostAddresses($name)|Where-Object{$_.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork})}catch{}
 if(-not $addresses.Count){[pscustomobject]@{Name=$name;Address='';Port=$Port;Connected=$false;ReportedName='';Detail='Name resolution failed'};continue}
 foreach($address in $addresses){
  $client=[Net.Sockets.TcpClient]::new();$watch=[Diagnostics.Stopwatch]::StartNew();$ok=$false;$identity='';$detail=''
  try{
   $task=$client.ConnectAsync($address,$Port)
   if(-not $task.Wait(2500)){throw 'TCP connect timeout'}
   $ok=$client.Connected
   $stream=$client.GetStream();$stream.ReadTimeout=4000;$stream.WriteTimeout=1000
   $writer=[IO.StreamWriter]::new($stream,[Text.UTF8Encoding]::new($false),4096,$true);$writer.AutoFlush=$true
   $writer.WriteLine('{"action":"status"}')
   $reader=[IO.StreamReader]::new($stream,[Text.Encoding]::UTF8,$false,4096,$true)
   $data=$reader.ReadLine()|ConvertFrom-Json
   $identity=[string]$data.computer
   $detail=$(if(-not $data.ok){'Invalid agent response'}elseif($identity -ine $name){'WARNING: name resolves to another cockpit'}else{'Agent responds; version '+$data.version})
  }catch{$detail=$_.Exception.GetBaseException().Message}finally{$client.Close();$watch.Stop()}
  [pscustomobject]@{Name=$name;Address=$address.ToString();Port=$Port;Connected=$ok;ReportedName=$identity;Milliseconds=$watch.ElapsedMilliseconds;Detail=$detail}
 }
}
