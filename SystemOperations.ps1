#Requires -Version 5.1
# Runs only in the agent's isolated worker. Input is an allowlisted operation, never code.
function Invoke-SystemOperation([string]$InstallRoot,[string]$Operation,$Parameters) {
    $ErrorActionPreference='Stop'
    . (Join-Path $InstallRoot 'StartupManagement.ps1')
    $script:SystemStore=Join-Path $env:ProgramData 'SIMRACE-SystemManagement'
    . (Join-Path $InstallRoot 'WindowsUpdateLock.ps1') -NoUi
    if($Operation -notin 'birdenroll13','netbird13','inspect','wu-status','wu-disable','wu-enable-manual','startup-preview','startup-disable','startup-restore'){throw 'Неизвестная системная операция'}
    $result=@{ok=$true;entries=@();warnings=@();updateLock=$null}
    if($Operation -in 'birdenroll13','netbird13','wu-disable','wu-enable-manual','startup-disable','startup-restore'){
        try{$filter=Get-CimInstance -Namespace 'root\standardcimv2\embedded' -ClassName UWF_Filter -OperationTimeoutSec 5 -ErrorAction Stop}catch{throw 'Не удалось прочитать текущее состояние UWF. Изменения не начаты.'}
        if(-not $filter -or $filter.CurrentEnabled){throw 'Для системного обслуживания нужна подтверждённая выключенная UWF в текущем сеансе.'}
        Assert-UwfOff
    }
    switch($Operation){
        'birdenroll13' {
            if($env:COMPUTERNAME -cne 'SIMRACE-13' -or $filter.NextEnabled -ne $false){throw 'Only SIMRACE-13'}
            . (Join-Path $InstallRoot 'NetBird13.ps1')
            Connect-ClubNetBird $Parameters
        }
        'netbird13' {
            if($env:COMPUTERNAME -cne 'SIMRACE-13' -or $filter.NextEnabled -ne $false){throw 'Нужен №13 в режиме обслуживания'}
            . (Join-Path $InstallRoot 'NetBird13.ps1')
            Install-ClubNetBird
        }
        'wu-disable' {$result.updateLock=Invoke-UpdateLockOperation 'Disable'}
        'wu-enable-manual' {$result.updateLock=Invoke-UpdateLockOperation 'Enable'}
        'wu-status' {$result.updateLock=Get-UpdateLockReport}
        {$_ -in 'inspect','startup-preview'} {
            $inventory=Get-StartupInventory
            $entries=@($inventory.entries)
            if($Operation -eq 'startup-preview'){
                $path=[string]$Parameters.programPath
                if($path -notmatch '^[A-Za-z]:\\[^\r\n"]+\.exe$'){throw 'Укажи полный путь к EXE, без аргументов'}
                $path=[IO.Path]::GetFullPath($path)
                $entries=@($entries|Where-Object{$_.program -ieq $path})
            }
            $result.entries=@($entries|ForEach-Object{Get-PublicStartupEntry $_})
            $result.warnings=@($inventory.warnings)
            $result.notFound=($Operation -eq 'startup-preview' -and -not $entries.Count)
            $result.updateLock=Get-UpdateLockReport
        }
        {$_ -in 'startup-disable','startup-restore'} {
            foreach($expected in @($Parameters.entries)){
                try{$message=Set-StartupEntryState $expected ($Operation -eq 'startup-restore');$result.entries+=@{id=$expected.id;ok=$true;message=$message}}
                catch{$result.ok=$false;$result.entries+=@{id=$expected.id;ok=$false;message=$_.Exception.Message}}
            }
            $result.updateLock=Get-UpdateLockReport
        }
    }
    return $result
}
