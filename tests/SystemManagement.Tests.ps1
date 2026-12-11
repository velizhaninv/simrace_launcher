#Requires -Version 5.1
# Synthetic workers and API requests, no Windows settings or club computers are touched.
$ErrorActionPreference='Stop'
function Assert($v,$m){if(-not $v){throw $m}}
$repo=Split-Path $PSScriptRoot -Parent
$temp=Join-Path ([IO.Path]::GetTempPath()) ('simrace-system-'+[guid]::NewGuid().ToString('N'))
New-Item $temp -ItemType Directory|Out-Null
$dataBefore=$env:ProgramData;$env:ProgramData=$temp
function Write-Log($s){}
function Get-Pending{''}
$script:Root=$temp;$script:State='idle'
. (Join-Path $repo 'SystemManagement.ps1')
New-Item (Join-Path $temp 'SIMRACE-SystemManagement') -ItemType Directory|Out-Null
$worker=@'
function Invoke-SystemOperation($Root,$Operation,$Parameters){
 if($Operation -eq 'wu-disable'){Start-Sleep -Milliseconds 80;throw 'Synthetic permission denial'}
 $entry=@{id=('a'*64);fingerprint=('b'*64);supported=$true;source='Run';command='"C:\Fixtures\app.exe"';program='C:\Fixtures\app.exe';state='enabled'}
 return @{ok=$true;entries=@($entry);warnings=@();updateLock=@{state='off';observedAt=[datetime]::UtcNow.ToString('o')}}
}
'@
Set-Content (Join-Path $temp 'SystemOperations.ps1') $worker
function Wait-Worker {
 $limit=(Get-Date).AddSeconds(10)
 while($script:SystemJob -and (Get-Date) -lt $limit){Update-SystemManagement;Start-Sleep -Milliseconds 20}
 Assert (-not $script:SystemJob) 'Worker did not finish'
}
try {
 $bad=Start-SystemOperation ([pscustomobject]@{operation='Invoke-Expression';requestId='fixture-request-0001';parameters=@{}}) 'test'
 Assert (-not $bad.ok) 'Arbitrary operation accepted'
 $request=[pscustomobject]@{operation='inspect';requestId='fixture-request-0002';parameters=@{}}
 $accepted=Start-SystemOperation $request 'test';Assert ($accepted.ok -and $accepted.operation.state -eq 'accepted') 'Operation not accepted asynchronously'
 $same=Start-SystemOperation $request 'test';Assert ($same.duplicate -and $same.operation.id -ceq $accepted.operation.id) 'Duplicate replayed'
 $request.parameters=@{changed=$true};Assert (-not (Start-SystemOperation $request 'test').ok) 'Reused request ID accepted with different input'
 Wait-Worker
 Assert ($script:SystemLast.state -eq 'succeeded' -and $script:SystemLast.result.previewId) ("Inspection result/preview missing: "+($script:SystemLast|ConvertTo-Json -Compress -Depth 7))
 $previewId=$script:SystemLast.result.previewId
 $request=[pscustomobject]@{operation='startup-disable';requestId='fixture-request-0003';parameters=@{previewId='missing';entryIds=@('a'*64)}}
 Assert (-not (Start-SystemOperation $request 'test').ok) 'Missing preview accepted'
 $request.parameters.previewId=$previewId;$request.parameters.entryIds=@('c'*64)
 Assert (-not (Start-SystemOperation $request 'test').ok) 'Unreviewed entry accepted'
 $request.parameters.entryIds=@('a'*64)
 $start=Start-SystemOperation $request 'test';Assert ($start.ok -and (Test-SystemBusy)) 'Reviewed operation not queued'
 $other=[pscustomobject]@{operation='inspect';requestId='fixture-request-0004';parameters=@{}}
 Assert (-not (Start-SystemOperation $other 'test').ok) 'Conflicting operation accepted'
 Wait-Worker
 $script:State='updating';Assert (-not (Start-SystemOperation $other 'test').ok) 'Legacy update conflict ignored';$script:State='idle'
 $failure=Start-SystemOperation ([pscustomobject]@{operation='wu-disable';requestId='fixture-request-0005';parameters=@{}}) 'test';Assert $failure.ok 'Failure fixture not accepted'
 Wait-Worker;Assert ($script:SystemLast.state -eq 'failed' -and $script:SystemLast.error -match 'Synthetic') 'Worker failure reported as success'
 $script:SystemJob=@{Operation='startup-disable';Async=[pscustomobject]@{IsCompleted=$false};Started=(Get-Date).AddSeconds(-181);TimedOut=$false;Record=$script:SystemLast}
 $script:SystemJob.Record.state='running';Update-SystemManagement
 Assert ($script:SystemJob.TimedOut -and $script:SystemLast.state -eq 'unknown' -and (Test-SystemBusy)) 'Timeout allowed an unsafe retry'
 $script:SystemJob=$null
 $log=Get-Content (Join-Path $temp 'SIMRACE-SystemManagement/operations.jsonl') -Raw
 Assert (-not $log.Contains('C:\Fixtures\app.exe')) 'Command line leaked into audit'
 # Agent source authorization, old installation, and both directions of command conflict.
 $errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $repo 'SimraceAgent.ps1'),[ref]$null,[ref]$errors)
 foreach($fn in $ast.FindAll({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -in 'Invoke-NetRequest','Invoke-Request'},$true)){Invoke-Expression ($fn.Extent.Text -replace '^function\s+','function script:')}
 function Test-AdminSource($r){$script:Allowed}
 $script:Allowed=$false;$script:SystemManagementAvailable=$true;$ip=[Net.IPAddress]::Loopback
 Assert (-not (Invoke-NetRequest ([pscustomobject]@{action='system-command';operation='inspect'}) $ip).ok) 'Unauthorized system operation'
 $script:Allowed=$true;$script:SystemManagementAvailable=$false
 Assert (-not (Invoke-NetRequest ([pscustomobject]@{action='system-command';operation='inspect'}) $ip).ok) 'Missing system module accepted'
 $script:SystemManagementAvailable=$true;$script:SystemJob=@{Operation='startup-disable'}
 Assert (-not (Invoke-NetRequest ([pscustomobject]@{action='reboot'}) $ip).ok) 'Legacy network operation bypassed system lock'
 $thrown=$false;try{Invoke-Request ([pscustomobject]@{action='uwf'})}catch{$thrown=$true};Assert $thrown 'Local UWF operation bypassed system lock'
 $script:SystemJob=$null
 $env:ProgramData=Join-Path $temp 'missing-audit-store'
 $denied=Start-SystemOperation ([pscustomobject]@{operation='wu-disable';requestId='fixture-request-0006';parameters=@{}}) 'test'
 Assert (-not $denied.ok -and -not $script:SystemJob) 'Mutation started without an audit journal'
 'PASS: allowlist, async lifecycle, exact preview selection, replay/conflict, failure, timeout/unknown, source auth and secret-free audit'
}finally{
 if($script:SystemJob -and $script:SystemJob.Ps){$script:SystemJob.Ps.Stop();$script:SystemJob.Ps.Dispose()}
 $env:ProgramData=$dataBefore;Remove-Item $temp -Recurse -Force
}
