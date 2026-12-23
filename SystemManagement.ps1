#Requires -Version 5.1
# Agent-only lifecycle. Shares the existing authenticated TCP transport.
$script:SystemJob=$null
$script:SystemLast=$null
$script:SystemTelemetry=$null
$script:SystemNext=[datetime]::MinValue
$script:SystemPreviews=@{}
$script:SystemRecent=@{}
function Test-SystemBusy {
    return [bool]($script:SystemJob -and $script:SystemJob.Operation -notin 'inspect','wu-status','startup-preview')
}
function Write-SystemAudit([string]$Event,$Operation,[switch]$Required) {
    if($Operation.initiator -eq 'agent-telemetry'){return}
    try {
        # No registry values, command lines or credentials are written to the journal.
        $folder=Join-Path $env:ProgramData 'SIMRACE-SystemManagement'
        $row=@{at=[datetime]::UtcNow.ToString('o');computer=$env:COMPUTERNAME;event=$Event;id=$Operation.id;requestId=$Operation.requestId;operation=$Operation.operation;initiator=$Operation.initiator;state=$Operation.state;error=$Operation.error}
        Add-Content -LiteralPath (Join-Path $folder 'operations.jsonl') -Value ($row|ConvertTo-Json -Compress) -Encoding UTF8
        $snapshot=$Operation|Select-Object id,requestId,operation,initiator,state,error,acceptedAt,startedAt,finishedAt,requestHash
        $safeResult=$null
        if($Operation.operation -in 'startup-disable','startup-restore' -and $Operation.result){$safeResult=@{ok=$Operation.result.ok;entries=@($Operation.result.entries|Select-Object id,ok,message)}}
        $snapshot|Add-Member NoteProperty result $safeResult
        $snapshot|ConvertTo-Json -Compress -Depth 6|Set-Content -LiteralPath (Join-Path $folder 'last-operation.json') -Encoding UTF8
    }catch{if($Required){throw 'Не удалось сохранить журнал: операция не запущена.'};Write-Log 'Не удалось сохранить журнал системной операции.'}
}
function Get-SystemOperationSnapshot {
    $record=$script:SystemLast
    if(-not $record){return $null}
    return @{id=$record.id;requestId=$record.requestId;operation=$record.operation;state=$record.state;acceptedAt=$record.acceptedAt;startedAt=$record.startedAt;finishedAt=$record.finishedAt;error=$record.error;initiator=$record.initiator}
}
function Initialize-SystemManagement {
    . (Join-Path $script:Root 'StartupManagement.ps1')
    Initialize-SystemStore
    try {
        $file=Join-Path $env:ProgramData 'SIMRACE-SystemManagement\last-operation.json'
        if(Test-Path -LiteralPath $file){
            $record=Get-Content -LiteralPath $file -Raw -Encoding UTF8|ConvertFrom-Json
            if($record.state -in 'accepted','running'){$record.state='unknown';$record.error='Служба перезапустилась: результат предыдущей операции неизвестен. Получи свежие данные перед повтором.'}
            $script:SystemLast=$record
            if($record.requestId){$script:SystemRecent[$record.requestId]=$record}
        }
    }catch{Write-Log 'Журнал прошлой системной операции не прочитан.'}
}
function Start-SystemOperation($Request,[string]$Initiator,[switch]$SignedNetBird) {
    $op=[string]$Request.operation;$parameters=$Request.parameters
    if($op -in 'netbird13','birdenroll13'){
        if(!$SignedNetBird -or $env:COMPUTERNAME -cne 'SIMRACE-13'){return @{ok=$false;error='Требуется подписанная команда Control для №13'}}
        $parameters=if($op -eq 'birdenroll13'){@{sealed=[string]$Request.parameters.sealed}}else{@{}}
    }elseif($op -notin 'inspect','wu-status','wu-disable','wu-enable-manual','startup-preview','startup-disable','startup-restore'){return @{ok=$false;error='Операция не разрешена'}}
    $rid=[string]$Request.requestId
    if($rid -notmatch '^[a-zA-Z0-9-]{12,80}$'){return @{ok=$false;error='Нужен уникальный requestId'}}
    $sha=[Security.Cryptography.SHA256]::Create()
    try{$hash=[Convert]::ToBase64String($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes("$op|$($parameters|ConvertTo-Json -Compress -Depth 6)")))}finally{$sha.Dispose()}
    if($script:SystemRecent.ContainsKey($rid)){
        $previous=$script:SystemRecent[$rid]
        if($previous.requestHash -cne $hash){return @{ok=$false;error='requestId уже использован для других параметров'}}
        return @{ok=$true;duplicate=$true;operation=@{id=$previous.id;requestId=$rid;state=$previous.state}}
    }
    if($script:SystemJob){return @{ok=$false;error='Дождись завершения текущего чтения или системной операции'}}
    if($script:State -ne 'idle' -or (Get-Pending) -or $script:SteamJob -or $script:LaunchGameCmd -or $script:CancelLaunchCmd -or $script:CloseGameCmd -or $script:StartSessionCmd -or $script:EndSessionCmd -or $script:MinimizeCmd -or $script:RadminCmd){return @{ok=$false;error='Кокпит выполняет другую команду'}}
    if($op -in 'startup-disable','startup-restore'){
        $preview=$script:SystemPreviews[[string]$parameters.previewId]
        if(-not $preview -or $preview.expires -lt (Get-Date)){return @{ok=$false;error='Предварительный список устарел. Повтори поиск совпадений'}}
        $ids=@($parameters.entryIds|Select-Object -Unique)
        if(-not $ids.Count -or $ids.Count -gt 100){return @{ok=$false;error='Выбери от 1 до 100 точных записей'}}
        $entries=@()
        foreach($id in $ids){$entry=@($preview.entries|Where-Object{$_.id -ceq [string]$id});if($entry.Count -ne 1 -or -not $entry[0].supported){return @{ok=$false;error='Выбрана отсутствующая или неподдерживаемая запись'}};$entries+=$entry[0]}
        $parameters=@{entries=$entries}
    }
    $record=[pscustomobject]@{id=[guid]::NewGuid().ToString('N');requestId=$rid;operation=$op;state='accepted';acceptedAt=[datetime]::UtcNow.ToString('o');startedAt='';finishedAt='';error='';initiator=$Initiator;requestHash=$hash;result=$null}
    try{
        Write-SystemAudit 'dispatching' $record -Required
        if($op -eq 'birdenroll13'){$parameters.key=$script:EnrollmentKey}
        $ps=[powershell]::Create()
        [void]$ps.AddScript({param($Root,$Operation,$Parameters)
            . (Join-Path $Root 'SystemOperations.ps1')
            Invoke-SystemOperation $Root $Operation $Parameters
        }).AddArgument($script:Root).AddArgument($op).AddArgument($parameters)
        $script:SystemJob=@{Ps=$ps;Async=$ps.BeginInvoke();Operation=$op;Record=$record;Started=(Get-Date);TimedOut=$false}
        $script:SystemLast=$record;$script:SystemRecent[$rid]=$record
        if($script:SystemRecent.Count -gt 64){$old=@($script:SystemRecent.Values|Sort-Object acceptedAt|Select-Object -First 1);$script:SystemRecent.Remove($old[0].requestId)}
        Write-SystemAudit 'accepted' $record
        return @{ok=$true;operation=@{id=$record.id;requestId=$rid;state='accepted'}}
    }catch{if($ps){$ps.Dispose()};return @{ok=$false;error=$_.Exception.Message}}
}
function Update-SystemManagement {
    if($script:SystemJob){
        $job=$script:SystemJob;$record=$job.Record
        if($record.state -eq 'accepted'){$record.state='running';$record.startedAt=[datetime]::UtcNow.ToString('o');Write-SystemAudit 'running' $record}
        if(-not $job.Async.IsCompleted){
            if(-not $job.TimedOut -and ((Get-Date)-$job.Started).TotalSeconds -gt 180){$job.TimedOut=$true;$record.state='unknown';$record.error='Время ожидания истекло. Операция ещё может выполняться; повтор заблокирован до её завершения.';Write-SystemAudit 'timeout' $record}
            return
        }
        try{
            $results=@($job.Ps.EndInvoke($job.Async));$result=@($results|Where-Object{$null -ne $_.ok})|Select-Object -Last 1
            if(-not $result){throw $(if($job.Ps.Streams.Error.Count){[string]$job.Ps.Streams.Error[0]}else{'Исполнитель не вернул подтверждение'})}
            $record.result=$result
            if($result.updateLock){$script:SystemTelemetry=$result.updateLock}
            if($job.Operation -in 'inspect','startup-preview'){
                $previewKey=[guid]::NewGuid().ToString('N')
                $script:SystemPreviews=@{};$script:SystemPreviews[$previewKey]=@{entries=@($result.entries);expires=(Get-Date).AddMinutes(10)}
                $result.previewId=$previewKey
            }
            $record.state=$(if($result.ok){'succeeded'}else{'failed'})
            if(-not $result.ok){$record.error='Не все записи изменены. См. результат каждой записи.'}
        }catch{$record.state='failed';$record.error=$_.Exception.Message}
        finally{
            $record.finishedAt=[datetime]::UtcNow.ToString('o');$script:SystemJob=$null;$job.Ps.Dispose();$script:SystemNext=(Get-Date).AddSeconds(30)
            Write-SystemAudit 'finished' $record
        }
    }
    # Read-only status refresh. Never queues a mutation for an offline cockpit.
    if(-not $script:SystemJob -and (Get-Date) -ge $script:SystemNext -and $script:State -eq 'idle'){
        $script:SystemNext=(Get-Date).AddSeconds(30)
        $previous=$script:SystemLast
        $null=Start-SystemOperation ([pscustomobject]@{operation='wu-status';parameters=@{};requestId=('telemetry-'+[guid]::NewGuid().ToString('N'))}) 'agent-telemetry'
        if($script:SystemJob -and $script:SystemJob.Record.initiator -eq 'agent-telemetry'){$script:SystemRecent.Remove($script:SystemJob.Record.requestId)}
        $script:SystemLast=$previous
    }
}
