# No caller supplied URL, installer, arguments or enrollment credentials.
function Connect-ClubNetBird($Envelope) {
    $ErrorActionPreference='Stop'
    if($env:COMPUTERNAME -cne 'SIMRACE-13'){throw 'Only SIMRACE-13'}
    $exe=Join-Path $env:ProgramFiles 'NetBird\netbird.exe'
    $sig=Get-AuthenticodeSignature -LiteralPath $exe
    if($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '^CN=NetBird GmbH,'){throw 'Invalid NetBird signature'}
    if((Get-Service NetBird).Status -ne 'Running'){throw 'NetBird service is offline'}
    $current=(& $exe status | Out-String)
    if($current -match 'Management:\s*Connected|NetBird IP:\s*\d+\.'){throw 'NetBird already configured'}
    $path=Join-Path $script:SystemStore ('nb-'+[guid]::NewGuid().ToString('N')+'.tmp')
    $raw=$null
    try {
        $raw=$Envelope.key.Decrypt([Convert]::FromBase64String($Envelope.sealed),[Security.Cryptography.RSAEncryptionPadding]::OaepSHA256)
        if([Text.Encoding]::ASCII.GetString($raw) -notmatch '\A[a-zA-Z0-9_-]{20,128}\z'){throw 'Invalid format'}
        $stream=[IO.File]::Open($path,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
        try{$stream.Write($raw,0,$raw.Length)}finally{$stream.Dispose()}
        $proc=Start-Process -FilePath $exe -ArgumentList ('up --no-browser --management-url https://api.netbird.io:443 --setup-key-file "'+$path+'"') -PassThru -WindowStyle Hidden
        if(!$proc.WaitForExit(60000)){$proc.Kill();throw 'Timeout'}
        if($proc.ExitCode -ne 0){throw 'Enrollment refused'}
    }catch{throw 'NetBird enrollment failed'}
    finally{
        if($raw){[Array]::Clear($raw,0,$raw.Length)}
        if([IO.File]::Exists($path)){[IO.File]::Delete($path)}
    }
    if((& $exe status | Out-String) -notmatch 'Management:\s*Connected'){throw 'Check NetBird management connection'}
}
function Assert-NetBirdPackage([string]$Path) {
    if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ne '875193AB7A34CFE9980956D079103C0B9B091F0237D9C44D4613052B9974C4FD') { throw 'NetBird: неверная контрольная сумма' }
    $sig=Get-AuthenticodeSignature -LiteralPath $Path
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '^CN=NetBird GmbH,') { throw 'NetBird: неверная подпись' }
}
function Install-ClubNetBird {
    $ErrorActionPreference='Stop'
    if ($env:COMPUTERNAME -cne 'SIMRACE-13') { throw 'Только SIMRACE-13' }
    $binary=Join-Path $env:ProgramFiles 'NetBird\netbird.exe'
    if (Get-Service NetBird -ErrorAction SilentlyContinue) { throw 'NetBird уже установлен. Конфигурация сохранена.' }
    if (Test-Path -LiteralPath $binary) { throw 'Найдена неполная установка NetBird' }
    $path=Join-Path $env:ProgramFiles ("SIMRACE\Launcher\netbird-"+[guid]::NewGuid().ToString('N')+'.exe')
    try {
        $ProgressPreference='SilentlyContinue'
        [Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -UseBasicParsing -Uri 'https://github.com/netbirdio/netbird/releases/download/v0.84.1/netbird_installer_0.84.1_windows_amd64.exe' -OutFile $path -TimeoutSec 100
        Assert-NetBirdPackage $path
        . "$PSScriptRoot\CockpitNetwork.ps1"
        $reply=& $script:QueryScript @('SIMRACE-13') 47615 '{"action":"status"}' '' @{} '' "$PSScriptRoot\cockpit-networks.json" 'SIMRACE-14' 14
        $v=$reply.Results['SIMRACE-13']|ConvertFrom-Json
        if (!$v.ok -or $v.computer -cne 'SIMRACE-13' -or $v.state -ne 'idle' -or $v.session.active -ne $false -or $v.session.game -or $v.gameRunning -ne $false -or $v.startingSession -or $v.launchingGame -or $v.pendingLaunchId -or !$v.uwfKnown -or $v.uwfNow -or $v.uwfNext) {throw '№13 не готов к установке'}
        $proc=Start-Process -FilePath $path -ArgumentList '/S' -WorkingDirectory $PSScriptRoot -WindowStyle Hidden -Wait -PassThru
        if ($proc.ExitCode -ne 0) {throw "NetBird: код установки $($proc.ExitCode)"}
        (Get-Service NetBird).WaitForStatus('Running',[TimeSpan]::FromSeconds(30))
        if (![IO.File]::Exists($binary)) {throw 'Не найден клиент NetBird'}
    } finally {
        if ([IO.File]::Exists($path)) {[IO.File]::Delete($path)}
    }
}
