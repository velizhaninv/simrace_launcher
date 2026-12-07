#Requires -Version 5.1
# Synthetic PINs only. All disk writes use a temporary folder, all networking is mocked.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
function Assert($v,$m){if(-not $v){throw $m}}
function Throws([scriptblock]$f,$m){$thrown=$false;try{&$f|Out-Null}catch{$thrown=$true};Assert $thrown $m}
$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'SimraceAgent.ps1'),[ref]$null,[ref]$errors)
if($errors){throw ($errors|Out-String)}
$names=@('Test-PinConfig','Protect-PinBytes','Get-LauncherPinConfig','Save-LauncherPinConfig','New-LauncherPinConfig','Initialize-PinKey','Receive-LauncherPin','Test-LauncherPin','Test-Token','Invoke-Request','Invoke-NetRequest','Update-PinSync')
foreach($fn in $ast.FindAll({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in $names},$true)){Invoke-Expression ($fn.Extent.Text -replace '^function\s+','function script:')}
function Write-Log($s){$script:Logs+=@($s)}
function Get-UwfFilter{[pscustomobject]@{CurrentEnabled=$false}}
function Test-AdminSource($r){$script:Allowed}
function Get-Pending{''}
$dir=Join-Path ([IO.Path]::GetTempPath()) ('simrace-pin-'+[guid]::NewGuid().ToString('N'));New-Item $dir -ItemType Directory|Out-Null
$script:PinFile=Join-Path $dir 'source.dat'
function Get-PrivatePinFile {$script:PinFile}
# DPAPI runs for real in Windows CI. It is not available on macOS.
if($env:OS -ne 'Windows_NT'){function Protect-PinBytes([byte[]]$Bytes,[bool]$Decrypt){return $Bytes}}
$savedName=$env:COMPUTERNAME;$savedData=$env:ProgramData
if(-not $env:ProgramData){$env:ProgramData=$dir}
try {
 $script:Logs=@();$script:PinLoaded=$true;$script:PinConfig=$null;$script:AdminComputer='SIMRACE-14';$env:COMPUTERNAME='SIMRACE-14'
 $config=New-LauncherPinConfig '7319';Assert (Test-PinConfig $config) 'Generated verifier invalid'
 Assert (-not (Test-PinConfig @{id='bad';revision='1';salt='bad';hash='bad'})) 'Malformed config accepted'
 Throws {New-LauncherPinConfig '12ab'} 'Invalid PIN accepted'
 Save-LauncherPinConfig $config
 Assert ((Test-LauncherPin '7319') -and -not (Test-LauncherPin '8642')) 'Saved verifier not used'
 $script:PinLoaded=$false;$script:PinConfig=$null
 Assert ((Get-LauncherPinConfig).id -ceq $config.id) 'PIN lost after simulated restart/update'
 $raw=[IO.File]::ReadAllBytes($script:PinFile)
 if($env:OS -eq 'Windows_NT'){Assert (-not [Text.Encoding]::UTF8.GetString($raw).Contains($config.hash)) 'Verifier stored without DPAPI'}
 $script:Token='synthetic-token';$script:TokenUntil=(Get-Date).AddMinutes(1)
 Throws {Invoke-Request ([pscustomobject]@{action='change-pin';token='wrong';currentPin='7319';newPin='8642'})} 'PIN change without token'
 Throws {Invoke-Request ([pscustomobject]@{action='change-pin';token='synthetic-token';currentPin='0000';newPin='8642'})} 'Wrong old PIN accepted'
 $answer=Invoke-Request ([pscustomobject]@{action='change-pin';token='synthetic-token';currentPin='7319';newPin='8642'})
 Assert ($answer.ok -and -not $script:Token -and (Test-LauncherPin '8642') -and -not (Test-LauncherPin '7319')) 'PIN rotation/token invalidation failed'
 $newConfig=Get-LauncherPinConfig
 Assert ([long]$newConfig.revision -gt [long]$config.revision) 'Revision did not advance'
 Assert (-not ($script:Logs -match '7319|8642')) 'PIN leaked into logs'
 if($env:OS -eq 'Windows_NT'){
  $originalDrive=$env:SystemDrive
  $env:SystemDrive=Split-Path -Qualifier $script:PinFile
  function Get-UwfFilter{[pscustomobject]@{CurrentEnabled=$true}}
  function Invoke-TestPinCommit{$global:LASTEXITCODE=5}
  $script:Uwfmgr='Invoke-TestPinCommit'
  $rejected=New-LauncherPinConfig '5826'
  Throws {Save-LauncherPinConfig $rejected} 'Failed UWF commit reported success'
  Assert (Test-LauncherPin '8642') 'Failed commit changed active PIN'
  $script:PinLoaded=$false;$script:PinConfig=$null
  Assert (Test-LauncherPin '8642') 'Failed commit changed persisted PIN'
  function Get-UwfFilter{[pscustomobject]@{CurrentEnabled=$false}}
  $env:SystemDrive=$originalDrive
 }


 Initialize-PinKey
 $cipher=$script:PinKey.Encrypt([Text.Encoding]::UTF8.GetBytes(($newConfig|ConvertTo-Json -Compress)),$true)
 $payload=[Convert]::ToBase64String($cipher)
 $env:COMPUTERNAME='SIMRACE-TEST';$script:PinFile=Join-Path $dir 'peer.dat';$script:PinConfig=$null;$script:PinLoaded=$true
 $script:Allowed=$false;$request=[pscustomobject]@{action='set-admin-pin';payload=$payload};$ip=[Net.IPAddress]::Loopback
 Assert (-not (Invoke-NetRequest $request $ip).ok) 'Unauthorized PIN sync accepted'
 $script:Allowed=$true;Assert (Invoke-NetRequest $request $ip).ok 'Encrypted receiver failed'
 Assert (Test-LauncherPin '8642') 'Peer did not apply synced PIN'
 Assert (Invoke-NetRequest $request $ip).ok 'Duplicate sync not idempotent'
 $oldCipher=$script:PinKey.Encrypt([Text.Encoding]::UTF8.GetBytes(($config|ConvertTo-Json -Compress)),$true)
 Throws {Receive-LauncherPin ([Convert]::ToBase64String($oldCipher))} 'Stale verifier accepted'
 Throws {Receive-LauncherPin 'invalid-ciphertext'} 'Invalid ciphertext accepted'
 Assert (Test-LauncherPin '8642') 'Rejected sync altered current PIN'
 $env:COMPUTERNAME='SIMRACE-14';Assert (-not (Invoke-NetRequest $request $ip).ok) 'Peer overwrote source PIN'

 # Actual background worker and scheduling, with a synthetic transport in a temporary installation.
 $script:Root=$dir;$script:NetPort=1;$script:PinSyncJob=$null;$script:PinSyncNext=[datetime]::MinValue
 Set-Content (Join-Path $dir 'apps.json') '{"club":{"adminComputer":"SIMRACE-14","computers":2}}'
 $transport=@'
$script:QueryScript={
 param($Names,$Port,$Line,$VersionUrl,$Lines,$AddressFile,$ProfileFile,$Admin,$Count)
 $results=@{}
 foreach($n in $Names){
   if($n -eq 'SIMRACE-1'){$results[$n]=@{ok=$true;computer=$n;pinRevision=$Config.id}|ConvertTo-Json -Compress}
   else{$results[$n]=@{ok=$false;error='Synthetic offline'}|ConvertTo-Json -Compress}
 }
 @{Results=$results;Latest=''}
}
'@
 Set-Content (Join-Path $dir 'CockpitNetwork.ps1') $transport
 Update-PinSync
 Assert ([bool]$script:PinSyncJob) ("Sync worker not started: " + $Error[0].Exception.Message)
 $running=$script:PinSyncJob;Update-PinSync;Assert ($script:PinSyncJob -eq $running) 'Duplicate sync worker started'
 $limit=(Get-Date).AddSeconds(10)
 while(-not $running.Async.IsCompleted -and (Get-Date) -lt $limit){Start-Sleep -Milliseconds 20}
 Assert $running.Async.IsCompleted 'Sync worker hung'
 Update-PinSync
 Assert ($script:PinSyncSummary.updated -eq 1 -and $script:PinSyncSummary.total -eq 2 -and $script:PinSyncSummary.pending -contains 'SIMRACE-2') ("Offline PC not retained for retry: " + ($script:PinSyncSummary|ConvertTo-Json -Compress))
 # Next cycle sees PC 2 online and acknowledges its revision.
 Set-Content (Join-Path $dir 'fixture-key.xml') $script:PinKey.ToXmlString($true)
 $transport2=@'
$script:QueryScript={
 param($Names,$Port,$Line,$VersionUrl,$Lines,$AddressFile,$ProfileFile,$Admin,$Count)
 $results=@{}
 foreach($n in $Names){
  $rsa=[Security.Cryptography.RSACryptoServiceProvider]::new(2048);$rsa.PersistKeyInCsp=$false
  try{
   $rsa.FromXmlString((Get-Content (Join-Path (Split-Path $ProfileFile) 'fixture-key.xml') -Raw))
   if($Lines.ContainsKey($n)){
    $cmd=$Lines[$n]|ConvertFrom-Json
    if($Lines[$n].Contains($Config.hash)){throw 'Verifier sent in plaintext'}
    $data=[Text.Encoding]::UTF8.GetString($rsa.Decrypt([Convert]::FromBase64String($cmd.payload),$true))|ConvertFrom-Json
    if($data.hash -cne $Config.hash){throw 'Wrong encrypted verifier'}
    $results[$n]=@{ok=$true;pinRevision=$data.id}|ConvertTo-Json -Compress
   }else{
    $rev=$(if($n -eq 'SIMRACE-1'){$Config.id}else{''})
    $results[$n]=@{ok=$true;computer=$n;pinRevision=$rev;pinPublicKey=$rsa.ToXmlString($false)}|ConvertTo-Json -Compress
   }
  }finally{$rsa.Dispose()}
 }
 @{Results=$results;Latest=''}
}
'@
 Set-Content (Join-Path $dir 'CockpitNetwork.ps1') $transport2
 $script:PinSyncNext=[datetime]::MinValue;Update-PinSync;$running=$script:PinSyncJob
 $limit=(Get-Date).AddSeconds(10);while(-not $running.Async.IsCompleted -and (Get-Date) -lt $limit){Start-Sleep -Milliseconds 20}
 Update-PinSync;Assert ($script:PinSyncSummary.updated -eq 2 -and $script:PinSyncSummary.pending.Count -eq 0) 'Offline catchup failed'

 # Corruption must never silently restore the shipped default PIN.
 [IO.File]::WriteAllBytes($script:PinFile,[byte[]]@(1,2,3));$script:PinLoaded=$false;$script:PinConfig=$null
 Throws {Get-LauncherPinConfig} 'Corrupt storage silently fell back to default'
} finally {
 if($originalDrive){$env:SystemDrive=$originalDrive}
 $env:COMPUTERNAME=$savedName;$env:ProgramData=$savedData
 if($script:PinSyncJob){$script:PinSyncJob.Ps.Stop();$script:PinSyncJob.Ps.Dispose()}
 if($script:PinKey){$script:PinKey.Dispose()}
 Remove-Item $dir -Recurse -Force
}
'PASS: synthetic PIN change/auth/old-code revocation, DPAPI Windows storage/restart, encrypted peer sync/auth/replay/corruption, bounded worker and offline catchup'
