#Requires -Version 5.1
# Extract the real API handler; all authentication, transports and request bodies are fixtures.
$ErrorActionPreference='Stop'
function Assert($v,$m){if(-not $v){throw $m}}
$root=Split-Path $PSScriptRoot -Parent
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'WebPanel.ps1'),[ref]$null,[ref]$null)
$fn=$ast.Find({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-Api'},$true)
Invoke-Expression ($fn.Extent.Text -replace '^function\s+','function script:')
function Test-Token($r){$script:Authorized}
function Read-Body($r){$script:Body}
function Send-Json($c,$body,[int]$code=200,$h=@{}){return @{code=$code;body=$body}}
function Write-Log($s){}
function Invoke-CockpitCommand($names,$line,$lines=@{}){$script:Sent=@{names=$names;line=$line;lines=$lines};$result=@{};foreach($n in $names){$result[$n]=@{ok=$true;operation=@{id='fixture';state='accepted'}}};return $result}
$script:Names=@('TEST-1','TEST-2');$script:AdminUser='fixture-admin';$script:Authorized=$false;$script:Sent=$null
$request=[pscustomobject]@{HttpMethod='POST';Headers=@{'X-Simrace'='1'};RemoteEndPoint=@{Address=[Net.IPAddress]::Loopback}}
$context=@{Request=$request};$script:Body=[pscustomobject]@{names=@('TEST-1');operation='inspect';parameters=@{};requestId='fixture-request-0001';initiator='forged-client'}
Assert ((Invoke-Api $context '/api/system-command').code -eq 401) 'Missing session accepted'
$script:Authorized=$true;$request.Headers=@{}
Assert ((Invoke-Api $context '/api/system-command').code -eq 403) 'CSRF accepted'
$request.Headers=@{'X-Simrace'='1'};$request.HttpMethod='GET'
foreach($path in '/api/system-command','/api/system-details'){Assert ((Invoke-Api $context $path).code -eq 405) 'Read method accepted for POST API'}
$request.HttpMethod='POST';$script:Body.names=@('TEST-1','UNKNOWN')
Assert ((Invoke-Api $context '/api/system-command').code -eq 400 -and -not $script:Sent) 'Unknown target caused partial unexpected dispatch'
$script:Body.names=@('TEST-1');$script:Body.operation='powershell'
Assert ((Invoke-Api $context '/api/system-command').code -eq 400) 'Arbitrary PowerShell operation accepted'
$script:Body.operation='inspect';$reply=Invoke-Api $context '/api/system-command'
Assert ($reply.code -eq 200 -and $script:Sent.names -ceq 'TEST-1') 'Exact target not forwarded'
$forward=$script:Sent.lines['TEST-1']|ConvertFrom-Json
Assert ($forward.action -eq 'system-command' -and $forward.initiator -ne 'forged-client' -and $forward.requestId -ceq 'fixture-request-0001') 'Initiator/identity forwarding wrong'
$script:Body=[pscustomobject]@{names=@('TEST-1','TEST-2');operation='startup-disable';requestId='fixture-request-0002';targets=@{'TEST-1'=@{previewId='first';entryIds=@('entry-a')};'TEST-2'=@{previewId='second';entryIds=@('entry-b')}}}
$null=Invoke-Api $context '/api/system-command'
Assert (($script:Sent.lines['TEST-1']|ConvertFrom-Json).parameters.previewId -ceq 'first' -and ($script:Sent.lines['TEST-2']|ConvertFrom-Json).parameters.entryIds[0] -ceq 'entry-b') 'Per-PC preview targets mixed'
'PASS: system API authentication/CSRF/method/allowlist/exact targets/per-PC preview and server-owned initiator'
